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
# <INPUT_TRACE_DIR>/<position>-<test>.<failed|control>.jsonl for: every failed test,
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

  def start(browser)
    return unless enabled?

    @conn = connect(browser)
    @started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    cmd("Tracing.start", transferMode: "ReturnAsStream", streamFormat: "json",
        traceConfig: { recordMode: "recordAsMuchAsPossible", includedCategories: CATEGORIES })
    @start_error = nil
  rescue StandardError => e
    @conn = nil
    @start_error = e.class.name
  end

  # Returns the events of the finished trace, or nil. Always closes the connection.
  def stop
    return unless @conn

    done = Queue.new
    @conn.add_callback("Tracing.tracingComplete") { |params| done << params }
    t0 = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    cmd("Tracing.end")
    params = Timeout.timeout(20) { done.pop }
    @stop_ms = ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - t0) * 1000).round
    read_stream(params["stream"])
  rescue StandardError => e
    @start_error = e.class.name
    nil
  ensure
    begin
      @conn&.close
    rescue StandardError
      nil
    end
    @conn = nil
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

  def write(position, test_id, kind, events)
    FileUtils.mkdir_p(dir)
    return nil if Dir.glob(File.join(dir, "**", "*.jsonl")).sum { |f| File.size(f) } > MAX_TOTAL_BYTES

    path = File.join(dir, "#{position}-#{test_id.gsub(/[^A-Za-z0-9]+/, '_')[0, 80]}.#{kind}.jsonl")
    bytes = 0
    File.open(path, "w") do |f|
      filter(events).each do |line|
        s = JSON.generate(line)
        break if (bytes += s.bytesize + 1) > MAX_BYTES

        f.puts s
      end
    end
    path
  end
end
