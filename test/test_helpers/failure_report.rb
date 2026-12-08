require "json"
require "fileutils"
require "timeout"

# Failure report for system tests. Observation only.
#
# It adds no wait, no retry, no assertion and no error classification, and it
# never changes or hides the real failure (minitest still prints it as before).
# Everything here is off unless DIAG_ARTIFACT_DIR is set (CI sets it).
#
# What it adds for a failed test (printed as FAILURE_SUMMARY lines and written to
# <DIAG_ARTIFACT_DIR>/failures/<position>-<test>.json, which CI uploads):
#   the test, its position in the process, the seed, the Chrome and driver
#   versions, the failing step (test-file line), the error, the element named in
#   a Capybara message, the browser targets and window bounds when the test ended,
#   the full page-side input capture (no byte limit), and the last inputs with the
#   browser state read right after each one returned (DIAG_INPUT_STATE=1 only).
#
# For a passing test, DIAG_PASS_CONTROL=1 prints one INPUT_OK line (counts of the
# captured keydown, input and click events), so a log shows the capture works.
# For a failed test it also prints the failure-time canary (a synthetic keydown
# through the DOM, to tell dead listeners from a lost trusted input) and the
# Input.dispatch* command/response counts from the chromedriver verbose log
# (a command without a response was never acknowledged by the browser).
#
# The test data is synthetic. Raw driver and Chrome logs in the artifact carry
# URLs, element ids and field values of that synthetic data.
module FailureReport
  MESSAGE_BYTES = 400
  LINE_BYTES = 160
  INPUT_RING = 12

  ELEMENT_PATTERN = /(?:Unable to find|expected to find)\s+(?:visible\s+|non-visible\s+)?([a-z][a-z ]{0,20}?)\s*"([^"]{1,120})"/

  module_function

  def dir
    ENV["DIAG_ARTIFACT_DIR"].presence
  end

  def enabled?
    !dir.nil?
  end

  def pass_control?
    enabled? && ENV["DIAG_PASS_CONTROL"] == "1"
  end

  def input_state?
    enabled? && ENV["DIAG_INPUT_STATE"] == "1"
  end

  # Green-side baseline (DIAG_PASS_REGISTRY=1, diagnostic branches only): the
  # same focus/targets/window view FAILURE_PAGE prints for a failed test,
  # printed for every passing test, so a red can be compared against the green
  # shape of the same run.
  def pass_registry?
    enabled? && ENV["DIAG_PASS_REGISTRY"] == "1"
  end

  # One printable PASS_PAGE line: focus, active element, keydown count, CDP
  # targets and window bounds of a passing test. Same fields as failure_lines.
  def pass_line(test_id, capture, state)
    capture = {} unless capture.is_a?(Hash)
    state = {} unless state.is_a?(Hash)
    keydowns = Array(capture["inputLog"]).count { |e| e.to_s.include?(" keydown ") }
    targets = Array(state[:targets]).map { |t| "#{t[:type]}:#{t[:id]}:#{t[:attached]}" }.join(",")
    bounds = state[:window].is_a?(Hash) ? state[:window] : {}
    window = %w[windowState left top width height].map { |k| bounds[k] }.join(",")
    "PASS_PAGE test=#{clean(test_id, 200)} focus=#{capture['focus']} active=#{clean(capture['active'], 80)} " \
      "keydown_count=#{keydowns} targets=#{clean(targets, 200)} window=#{clean(window, 80)}"
  end

  # Extra Chrome flags: Chrome's own log, written inside the artifact directory.
  def chrome_args
    return [] unless enabled? && ENV["DIAG_CHROME_LOG"] == "1"

    FileUtils.mkdir_p(dir)
    args = [ "--enable-logging", "--log-level=0", "--log-file=#{File.join(dir, 'chrome.log')}" ]
    # Diagnostic branches only (#306): verbose Chrome input-routing and
    # navigation logging, to see where a dropped input stops inside the browser.
    vmodule = ENV["DIAG_CHROME_VMODULE"].to_s
    args += [ "--v=0", "--vmodule=#{vmodule}" ] unless vmodule.empty?
    args
  end

  # Printable ASCII only, bounded.
  def clean(value, limit)
    value.to_s.gsub(/[^\x20-\x7e]/, "?")[0, limit]
  end

  def element_from(message)
    match = ELEMENT_PATTERN.match(message.to_s)
    match ? "#{clean(match[1].strip, 20)} #{clean(match[2], 120)}" : "not named in the error"
  end

  # First frame of the backtrace inside the test directory, with the source line.
  def step_from(backtrace, root = Dir.pwd)
    frame = Array(backtrace).find { |f| f.to_s.match?(%r{(?:\A|/)test/.*\.rb:\d+}) }
    return "no test frame in the backtrace" unless frame

    path, line = frame.to_s.match(/\A(.*?):(\d+)/).captures
    text = begin
      File.readlines(File.expand_path(path, root))[line.to_i - 1].to_s.strip
    rescue SystemCallError
      ""
    end
    short = path.sub(%r{\A.*?(test/)}, '\1')
    "#{short}:#{line} #{clean(text, LINE_BYTES)}".strip
  end

  # Where the test method is defined (file:line), from Method#source_location. It
  # is NOT the failing line: it is only an anchor when the backtrace has no test frame.
  def definition_from(location, root = Dir.pwd)
    path, line = Array(location)
    return "unknown" unless path && line

    "#{File.expand_path(path, root).sub(%r{\A.*?/(test/)}, '\1')}:#{line}"
  end

  # Capybara collects matches inside a Fiber (Enumerator), so an error raised there
  # carries a backtrace that stops at the fiber boundary and holds no test frame.
  # This says how many frames there were and where the trace ends.
  def trace_tail(backtrace)
    frames = Array(backtrace)
    last = frames.last.to_s.sub(%r{\A.*?/(gems/|lib/|test/|app/)}, '\1')
    "#{frames.size} frames, last: #{clean(last, LINE_BYTES)}"
  end

  def summary(test_id:, position:, seed:, versions:, error:, backtrace:, location: nil)
    {
      test: clean(test_id, 200),
      position: position,
      seed: seed,
      chrome: clean(versions[:chrome], 40),
      chromedriver: clean(versions[:chromedriver], 80),
      step: step_from(backtrace),
      error_class: clean(error&.class&.name, 80),
      error: clean(error&.message.to_s.lines.first.to_s.chomp, MESSAGE_BYTES),
      element: element_from(error&.message),
      test_defined_at: definition_from(location),
      backtrace: trace_tail(backtrace)
    }
  end

  def summary_lines(hash)
    hash.map { |key, value| "FAILURE_SUMMARY #{key}=#{value}" }
  end

  def slug(position, test_id)
    format("%03d-%s", position.to_i, test_id.to_s.gsub(/[^A-Za-z0-9]+/, "_")[0, 80])
  end

  def write(position, test_id, payload)
    return unless enabled?

    FileUtils.mkdir_p(File.join(dir, "failures"))
    path = File.join(dir, "failures", "#{slug(position, test_id)}.json")
    File.write(path, JSON.pretty_generate(payload))
    path
  end

  # Browser-side state: targets and the window bounds, read over CDP. Read only.
  def browser_state(browser)
    targets = browser.execute_cdp("Target.getTargets")["targetInfos"].map do |t|
      { type: t["type"], attached: t["attached"], id: t["targetId"].to_s[0, 8], path: URI(t["url"].to_s).path.to_s[0, 80] }
    rescue URI::InvalidURIError
      { type: t["type"], attached: t["attached"], id: t["targetId"].to_s[0, 8], path: "?" }
    end
    window = browser.execute_cdp("Browser.getWindowForTarget")
    bounds = window["bounds"] || browser.execute_cdp("Browser.getWindowBounds", windowId: window["windowId"])["bounds"]
    { targets: targets, window: bounds, handles: browser.window_handles.size }
  rescue Timeout::Error
    { error: "timeout" }
  rescue StandardError => e
    { error: e.class.name }
  end

  # Recent inputs, newest last. Filled by ElementHook only when input_state?.
  def inputs
    @inputs ||= []
  end

  def reset_inputs(browser)
    @inputs = []
    @keys = []
    @browser = browser
    @started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  # Called after the driver command returned, so the input itself is not delayed.
  def after_input(kind)
    return unless input_state? && @browser

    entry = { input: kind, at_ms: ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - @started) * 1000).round }
    # Bounded: a wedged browser must not stall the test thread here.
    entry[:state] = begin
      Timeout.timeout(2) { browser_state(@browser) }
    rescue Timeout::Error
      { error: "timeout" }
    end
    inputs << entry
    inputs.shift while inputs.size > INPUT_RING
  rescue StandardError
    nil
  end

  # Wraps the native element's click and send_keys. The original result and any
  # error pass through unchanged; the record is made after the command returned.
  module ElementHook
    def click(*args, **kwargs, &block)
      result = super
      FailureReport.after_input(:click)
      result
    end

    def send_keys(*args)
      result = super
      FailureReport.after_input(:send_keys)
      result
    end
  end

  # Free record of each typing call: only a timestamp already in hand, no driver or
  # page call. Installed whenever diagnostics are on, and only read for a failed test.
  module KeyStamp
    def send_keys(*args)
      FailureReport.stamp_keys
      super
    end
  end

  def stamp_keys
    keys << ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - (@started || 0)) * 1000).round
    keys.shift while keys.size > INPUT_RING
  rescue StandardError
    nil
  end

  def keys
    @keys ||= []
  end

  def install_key_stamp
    return unless enabled?
    return if Selenium::WebDriver::Element.ancestors.include?(KeyStamp)

    Selenium::WebDriver::Element.prepend(KeyStamp)
  end

  # Failure time only, from the page capture and the browser state read after the
  # test failed: focus, active element, keydown count, targets, and the ms offsets
  # (since the test's setup) at which send_keys was called.
  def failure_lines(capture, state, stamps)
    capture = {} unless capture.is_a?(Hash)
    state = {} unless state.is_a?(Hash)
    keydowns = Array(capture["inputLog"]).count { |e| e.to_s.include?(" keydown ") }
    targets = Array(state[:targets]).map { |t| "#{t[:type]}:#{t[:id]}:#{t[:attached]}" }.join(",")
    [ "FAILURE_PAGE focus=#{capture['focus']} active=#{clean(capture['active'], 80)} keydown_count=#{keydowns} " \
      "targets=#{clean(targets, 200)}",
      "FAILURE_KEYS send_keys_at_ms=#{Array(stamps).join(',')}" ]
  end

  def install_hook
    return unless input_state?
    return if Selenium::WebDriver::Element.ancestors.include?(ElementHook)

    Selenium::WebDriver::Element.prepend(ElementHook)
  end
  # Failure-time canary (diagnostics only): dispatches one synthetic keydown
  # through the DOM and reports whether the page capture listeners saw it.
  # "delivered" means the listeners still fire, so a lost trusted input died
  # below the DOM; "undelivered" means the listener path itself is broken.
  def canary(browser)
    # The driver wraps the script as a function body, so it needs an explicit
    # return; without one the result is undefined and the probe never runs.
    script = <<~JS
      return (() => {
        if (!window.__inputLog) return JSON.stringify({ outcome: "no-capture" });
        const before = window.__inputLog.length;
        const target = document.activeElement || document.documentElement;
        target.dispatchEvent(new KeyboardEvent("keydown", { key: "F24", bubbles: true }));
        const grew = window.__inputLog.length > before;
        const seen = window.__inputLog.slice(before).some((e) => String(e).includes("F24"));
        return JSON.stringify({ outcome: (grew || seen) ? "delivered" : "undelivered" });
      })()
    JS
    result = browser.execute_script(script)
    return result["outcome"].to_s if result.is_a?(Hash)
    return "no-result" if result.nil?

    JSON.parse(result.to_s)["outcome"].to_s
  rescue StandardError => e
    "unavailable:#{e.class.name}"
  end

  # Counts Input.dispatch* commands and responses in a chromedriver verbose
  # log. A command without a response was never acknowledged by the browser.
  def input_cdp_counts(log_path)
    counts = Hash.new(0)
    return counts if log_path.to_s.empty? || !File.file?(log_path)

    File.foreach(log_path) do |line|
      next unless line =~ /WebSocket (Command|Response): (Input\.dispatch\w+)/

      counts["#{$2} #{$1.downcase}"] += 1
    end
    counts
  rescue SystemCallError
    {}
  end

  # The chromedriver session id, however the driver exposes it.
  def session_id(browser)
    return browser.session_id if browser.respond_to?(:session_id)

    bridge = browser.respond_to?(:bridge) ? browser.bridge : browser.instance_variable_get(:@bridge)
    bridge&.session_id
  rescue StandardError
    nil
  end

  # One printable FAILURE_INPUT_CDP line from input_cdp_counts.
  def input_cdp_line(counts, session: nil)
    sid = session.to_s
    sid = "?" if sid.empty?
    kinds = counts.keys.map { |key| key.split(" ").first }.uniq.sort
    parts = kinds.map do |kind|
      short = kind.sub("Input.dispatch", "").sub("Event", "").downcase
      "#{short}=#{counts["#{kind} command"]}/#{counts["#{kind} response"]}"
    end
    "FAILURE_INPUT_CDP session=#{sid[0, 8]} #{parts.empty? ? 'none' : parts.join(' ')}"
  end
end
# End of FailureReport diagnostics.
