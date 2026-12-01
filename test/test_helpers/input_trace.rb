require "json"
require "net/http"
require "fileutils"

# Diagnostics only, experiment (INPUT_TRACE_DIR set). Not a fix: it adds no wait,
# retry, assertion or app code and never changes what a test does or its result.
#
# Records a Chrome trace of the input categories for each test through a SECOND
# DevTools connection to the browser (Tracing domain), separate from the one
# ChromeDriver uses. The trace is started in test setup and stopped in teardown,
# after the test body and after FailureReport has read the page, so nothing here
# runs between a test step and its assertion. It writes only the filtered events
# (name, category, phase, time, thread and a few allowlisted args) to
# <INPUT_TRACE_DIR>/[<INPUT_TRACE_TAG>-]<position>-<test>.<failed|control>.jsonl for: every failed test,
# and the first passing test of each class (the control). Other tests are traced
# but nothing is kept. Synthetic test data only. A failure here is only warned.
#
# INPUT_TRACE_CONTROL=1 also keeps the first passing test of each class (one control).
#
# Evidence limits: a trace event shows that Chrome's own instrumentation reached a
# stage. A missing event can mean the stage did not happen or that the category does
# not cover it. A renderer-side ack is not proof of DOM dispatch; the page-side
# listeners (document capture and the window capture counters) are the DOM evidence.
module InputTrace
  CATEGORIES = %w[input latencyInfo].freeze
  MAX_BYTES = 1_500_000 # per kept trace file
  MAX_TOTAL_BYTES = 25_000_000 # all kept files of one run; later traces are not written
  KEEP_ARGS = %w[type data trace_id].freeze

  module_function

  def dir = ENV["INPUT_TRACE_DIR"].presence
  def enabled? = !dir.nil?

  # INPUT_TRACE_MODE=ring: one trace per browser, recorded into a ring buffer
  # (RING_KB) for the whole run. A passing test costs only the recording, with no
  # stop and no flush; the trace is read only when a test fails (then tracing
  # restarts) and, with INPUT_TRACE_CONTROL=1, once at the end of the run.
  RING_KB = 30_000
  RING_LEAD_US = 1_000_000 # a failed test's trace starts this long before its setup

  def ring? = ENV["INPUT_TRACE_MODE"] == "ring"

  # Trace timestamps are CLOCK_MONOTONIC microseconds on Linux, the same clock as this.
  def now_us = (Process.clock_gettime(Process::CLOCK_MONOTONIC) * 1_000_000).to_i

  def start(browser)
    return unless enabled?

    @test_start_us = now_us
    return if ring? && @conn && @ring_browser.equal?(browser)

    close_conn
    @conn = connect(browser)
    @ring_browser = browser
    begin_trace
    @start_error = nil
  rescue StandardError => e
    @conn = nil
    @start_error = e.class.name
  end

  def begin_trace
    config = { recordMode: ring? ? "recordContinuously" : "recordAsMuchAsPossible", includedCategories: CATEGORIES }
    config[:traceBufferSizeInKb] = RING_KB if ring?
    cmd("Tracing.start", transferMode: "ReturnAsStream", streamFormat: "json", traceConfig: config)
  end

  # Events of the failed test (ring mode): from RING_LEAD_US before its setup.
  def since_test_start(events) = events.select { |e| e["ts"].to_i >= @test_start_us - RING_LEAD_US }

  def close_conn
    @conn&.close
  rescue StandardError
    nil
  ensure
    @conn = nil
  end

  # Returns the events of the finished trace, or nil. Closes the connection, except in
  # ring mode with restart: true, where tracing starts again for the rest of the run.
  def stop(restart: false)
    return unless @conn

    done = Queue.new
    @conn.add_callback("Tracing.tracingComplete") { |params| done << params }
    t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    cmd("Tracing.end")
    params = Timeout.timeout(20) { done.pop }
    @stop_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000).round
    events = read_stream(params["stream"])
    begin_trace if restart && ring?
    events
  rescue StandardError => e
    @start_error = e.class.name
    close_conn
    nil
  ensure
    close_conn unless restart && ring? && @conn && @start_error.nil?
  end

  def start_error = @start_error
  def stop_ms = @stop_ms

  # The connection returns the whole reply; raise on a DevTools error, return the result.
  def cmd(method, **params)
    reply = @conn.send_cmd(method: method, params: params)
    raise "devtools error #{reply['error']['code']}" if reply["error"]

    reply["result"] || {}
  end

  def connect(browser)
    address = browser.capabilities["goog:chromeOptions"]["debuggerAddress"]
    ws = JSON.parse(Net::HTTP.get(URI("http://#{address}/json/version")))["webSocketDebuggerUrl"]
    Selenium::WebDriver::WebSocketConnection.new(url: ws)
  end

  def read_stream(handle)
    text = +""
    loop do
      chunk = cmd("IO.read", handle: handle, size: 200_000)
      text << chunk["data"].to_s
      break if chunk["eof"]
    end
    cmd("IO.close", handle: handle)
    JSON.parse(text)["traceEvents"] || []
  end

  def filter(events)
    events.filter_map do |e|
      next if e["name"].to_s.start_with?("VisibleUnits::")
      next unless e["cat"].to_s.split(",").any? { |c| CATEGORIES.include?(c) }

      out = { ts: e["ts"], ph: e["ph"], cat: e["cat"], name: e["name"], pid: e["pid"], tid: e["tid"], dur: e["dur"], id: e["id"] }.compact
      args = (e["args"] || {}).slice(*KEEP_ARGS)
      out[:args] = args.to_json[0, 300] unless args.empty?
      out
    end
  end

  # Returns the path, or nil when nothing was written. Nothing is dropped silently:
  # a file cut at MAX_BYTES ends with a {"truncated":true,...} line and a warning, and a
  # trace skipped because the directory (shared by every process of the run, measured
  # on disk) is over MAX_TOTAL_BYTES is recorded in dropped.txt and warned.
  def write(position, test_id, kind, events)
    FileUtils.mkdir_p(dir)
    tag = ENV["INPUT_TRACE_TAG"].to_s.gsub(/[^A-Za-z0-9]+/, "_")
    name = "#{tag.empty? ? '' : "#{tag}-"}#{position}-#{test_id.gsub(/[^A-Za-z0-9]+/, '_')[0, 80]}.#{kind}"
    used = Dir.glob(File.join(dir, "*.jsonl")).sum { |f| File.size(f) }
    if used > MAX_TOTAL_BYTES
      File.open(File.join(dir, "dropped.txt"), "a") { |f| f.puts "#{name} kind=#{kind} events=#{events.size} reason=total_cap used=#{used}" }
      warn "INPUT_TRACE dropped=#{name} reason=total_cap"
      return nil
    end

    path = File.join(dir, "#{name}.jsonl")
    lines = filter(events)
    bytes = 0
    kept = 0
    File.open(path, "w") do |f|
      lines.each do |line|
        s = JSON.generate(line)
        break if (bytes += s.bytesize + 1) > MAX_BYTES

        f.puts s
        kept += 1
      end
      if kept < lines.size
        f.puts JSON.generate(truncated: true, kept_events: kept, filtered_events: lines.size, all_events: events.size)
        warn "INPUT_TRACE truncated=#{name} kept=#{kept} of=#{lines.size}"
      end
    end
    path
  end
end
