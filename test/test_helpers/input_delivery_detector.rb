require "json"
require "fileutils"
require "time"
require "timeout"
require_relative "input_readiness_gate"

# Test harness only. Detection, never repair: after every real click or
# send_keys, confirm within DELIVERY_BUDGET that the document-start capture
# listener (INPUT_LOG_JS) logged that input on the SAME document. If it did not,
# raise InputReadinessGate::NotReady with the full context, so a lost input is
# named at the step that lost it instead of surfacing later as a missing value.
#
# The driver command returned without error when we check, so chromedriver
# acknowledged the input. A miss therefore means the event never reached the
# document's listeners (the input-loss family). Full CDP acknowledgement counts
# attach through FailureReport at teardown. The detector never retries, never
# resends and never touches app behavior.
#
# A navigation swaps the document id (Turbo visit or native form submit). A swap
# inside the check window means the input started or raced a navigation: the row
# is recorded with outcome=doc_changed and the check never raises.
module InputDeliveryDetector
  DELIVERY_BUDGET = 0.2 # seconds to wait for the capture log to show the input
  RECOVERY_PROBES = [ 1, 2, 5 ].freeze # benign Shift re-probes after a lost verdict; each delay follows the previous probe
  POLL_PAUSE = 0.02
  KEY_TYPES = %w[keydown].freeze
  CLICK_TYPES = %w[pointerdown mousedown click].freeze

  SNAPSHOT_JS = <<~JS.freeze
    return (function () {
      if (!window.__inputLogInstalled) return JSON.stringify({ installed: false });
      return JSON.stringify({ installed: true, total: window.__inputLog.length + (window.__inputLogDropped || 0),
        docId: window.__docId || null });
    })();
  JS

  CHECK_JS = <<~JS.freeze
    return (function () {
      if (!window.__inputLogInstalled) return JSON.stringify({ installed: false });
      var total = window.__inputLog.length + (window.__inputLogDropped || 0);
      var fresh = Math.min(window.__inputLog.length, Math.max(0, total - %<since>d));
      var types = %<types>s;
      var seen = window.__inputLog.slice(window.__inputLog.length - fresh).filter(function (e) {
        var type = e.split(" ")[1];
        return types.indexOf(type) >= 0;
      }).length;
      return JSON.stringify({ installed: true, docId: window.__docId || null, matched: seen,
        fresh: fresh, docAgeMs: Math.round(performance.now()) });
    })();
  JS

  State = Struct.new(:index)

  module Hook
    def click(*args, **kwargs, &block)
      InputDeliveryDetector.watch(self, :click, 1, CLICK_TYPES) { super }
    end

    def send_keys(*args)
      InputDeliveryDetector.watch(self, :send_keys, InputDeliveryDetector.key_count(args), KEY_TYPES) { super }
    end
  end

  class << self
    def install
      return if Selenium::WebDriver::Element.ancestors.include?(Hook)

      Selenium::WebDriver::Element.prepend(Hook)
    end

    def reset
      @state = State.new(0)
    end

    def key_count(args)
      args.flatten.sum { |a| a.is_a?(String) ? a.length : 1 }
    end

    # Runs the command, then verifies delivery. Without an armed browser, or
    # when the capture is not installed, it only runs the command.
    def watch(element, kind, count, types, clock: mono, sleeper: method(:sleep), recorder: nil, warner: method(:warn))
      browser = InputReadinessGate.armed_browser
      before = browser && snapshot(browser)
      result = yield
      return result unless before && count.positive?

      verify(element, browser, before, kind, count, types, clock: clock, sleeper: sleeper, recorder: recorder, warner: warner)
      result
    end

    def verify(element, browser, before, kind, count, types, clock:, sleeper:, recorder:, warner:)
      state.index += 1
      started = clock.call
      outcome = nil
      loop do
        outcome = read(browser, before, types)
        break if outcome.nil? || outcome[:ok]

        left = DELIVERY_BUDGET - (clock.call - started)
        break unless left > 0.001 # a float-sized remainder would never advance the clock

        sleeper.call([ POLL_PAUSE, left ].min)
      end
      return if outcome.nil?

      latency_ms = ((clock.call - started) * 1000).round
      outcome[:ok] = outcome[:ok] || exempt?(element, kind)
      verdict = if outcome[:ok] then "delivered"
      elsif outcome[:doc_changed] then "doc_changed"
      else "lost"
      end
      row = { index: state.index, kind: kind.to_s, expected: count, matched: outcome[:matched],
              outcome: verdict, doc_changed: outcome[:doc_changed], latency_ms: latency_ms, ok: outcome[:ok],
              doc_age_s: outcome[:doc_age_s], session_age_s: InputReadinessGate.session_age(clock: clock) }
      (recorder || method(:record)).call(row)
      # A document swap inside the window means the input started a navigation (a
      # native form submit lands the first read on the new document). That is not
      # evidence of loss, so it is telemetry only and never raises.
      return if outcome[:ok] || outcome[:doc_changed]

      DiagCapture.snapshot(browser, "at_drop", warner) # failure-time diagnostics (#306), observation only
      recovery_probes(browser, before, clock: clock, sleeper: sleeper, warner: warner)
      DiagCapture.alt_injection(browser, before, warner) # alt input paths on the deaf document (#306)
      DiagCapture.snapshot(browser, "after_probes", warner)

      line = "INPUT_CHECK outcome=lost #{row.map { |k, v| "#{k}=#{v.inspect}" }.join(' ')} doc=#{before['docId']}"
      warner.call(line)
      raise InputReadinessGate::NotReady,
            "input not delivered: #{kind} (expected >=1 of #{types.join('/')} for #{count} input(s)) was not logged by " \
            "the page capture within #{DELIVERY_BUDGET}s although the driver command returned without error " \
            "(input ##{state.index}, doc #{before['docId']}, " \
            "doc age #{outcome[:doc_age_s]}s, session age #{row[:session_age_s]}s, matched #{outcome[:matched]}). " \
            "Input was dropped below the DOM."
    end

    # Diagnostics only: after a lost verdict, re-probe the SAME document with
    # a benign Shift at +1s, +3s and +8s (cumulative) and record whether the
    # input path recovers on its own (CI evidence 2026-12-03: it does not).
    # The lost verdict still raises afterwards; nothing is retried or re-sent.
    def recovery_probes(browser, before, clock:, sleeper:, warner:)
      cumulative = 0
      RECOVERY_PROBES.each do |delay|
        sleeper.call(delay)
        cumulative += delay
        if InputReadinessGate.document_gone?(browser, before["docId"])
          warner.call("RECOVERY_PROBE delay_s=#{cumulative} outcome=doc_changed doc=#{before['docId']}")
          break
        end
        heard = InputReadinessGate.probe_once(browser, timeout: 0.3, clock: clock, sleeper: sleeper)
        warner.call("RECOVERY_PROBE delay_s=#{cumulative} outcome=#{heard ? 'heard' : 'not_heard'} doc=#{before['docId']}")
      end
    rescue StandardError => e
      warner.call("RECOVERY_PROBE outcome=error detail=#{e.class}")
    end

    def snapshot(browser)
      data = JSON.parse(browser.execute_script(SNAPSHOT_JS).to_s)
      data["installed"] ? data : nil
    rescue StandardError
      nil
    end

    # nil means the page could not be read (navigation in flight, wedged page):
    # not evidence of loss, so no verdict.
    def read(browser, before, types)
      data = JSON.parse(browser.execute_script(format(CHECK_JS, since: before["total"].to_i, types: JSON.generate(types))).to_s)
      return nil unless data["installed"]

      changed = data["docId"] != before["docId"]
      { ok: !changed && data["matched"].to_i >= 1, matched: data["matched"].to_i, doc_changed: changed,
        doc_age_s: (data["docAgeMs"].to_f / 1000).round(2) }
    rescue StandardError
      nil
    end

    # Inputs that legitimately produce no keydown/click on the document: file
    # inputs take a path, option elements are chosen without pointer events.
    def exempt?(element, kind)
      return element.tag_name.to_s == "option" if kind == :click

      element.attribute("type").to_s == "file"
    rescue StandardError
      false
    end

    def record(fields)
      dir = Rails.root.join("tmp/diagnostics")
      FileUtils.mkdir_p(dir)
      File.open(dir.join("input_delivery.jsonl"), "a") do |f|
        f.puts(JSON.generate({ ts: Time.now.utc.iso8601 }.merge(fields)))
      end
    rescue StandardError
      nil
    end

    def state
      @state ||= State.new(0)
    end

    def mono
      -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
    end
  end
end

# Guard comment: keeps the web editor from re-indenting the final line on bulk fill.

# Failure-time diagnostics (#306), always on. Observation only: at a
# lost-input verdict, print what the browser, its renderer processes and the page
# are doing (OS process and thread states, CDP metrics, a requestAnimationFrame
# probe, page focus/visibility). Runs only on a test that is already failing.
# Never retries, never touches app behavior, and every read is bounded and
# rescued so it cannot change the failure.
module DiagCapture
  CDP_BUDGET = 4
  JS = <<~JS.freeze
    (async function () {
      var raf = await new Promise(function (res) {
        var t = performance.now();
        requestAnimationFrame(function () { res(Math.round(performance.now() - t)); });
        setTimeout(function () { res(-1); }, 1500);
      });
      return JSON.stringify({ rafMs: raf, hasFocus: document.hasFocus(), vis: document.visibilityState,
        ready: document.readyState, active: document.activeElement && document.activeElement.tagName,
        inner: [innerWidth, innerHeight], outer: [outerWidth, outerHeight], dpr: devicePixelRatio,
        docAgeMs: Math.round(performance.now()), hidden: document.hidden });
    })()
  JS

  class << self
    def snapshot(browser, tag, warner)
      warner.call("DIAG_CAPTURE #{tag} begin utc=#{`date -u +%T.%N`.strip}")
      processes(tag, warner)
      cdp(browser, tag, warner)
      warner.call("DIAG_CAPTURE #{tag} end utc=#{`date -u +%T.%N`.strip}")
    rescue StandardError => e
      warner.call("DIAG_CAPTURE #{tag} error=#{e.class}")
    end

    LEN_JS = "return window.__inputLog ? window.__inputLog.length : -1;".freeze

    # On the SAME deaf document, try other input paths and log which, if any,
    # the page hears. Runs after the recovery probes, before the lost verdict
    # raises; nothing is retried.
    def alt_injection(browser, before, warner)
      steps = {
        "selenium_shift" => -> { browser.action.key_down(:shift).key_up(:shift).perform },
        "cdp_mouse" => lambda {
          %w[mouseMoved mousePressed mouseReleased].each do |type|
            browser.execute_cdp("Input.dispatchMouseEvent", type: type, x: 40, y: 40, button: "left", clickCount: 1)
          end
        },
        "bring_to_front" => -> { browser.execute_cdp("Page.bringToFront") },
        "focus_emulation" => -> { browser.execute_cdp("Emulation.setFocusEmulationEnabled", enabled: true) }
      }
      steps.each do |name, action|
        len0 = browser.execute_script(LEN_JS).to_i
        acted = begin
          Timeout.timeout(CDP_BUDGET) { action.call }
          "ok"
        rescue StandardError, Timeout::Error => e
          "error=#{e.class}"
        end
        sleep 0.4
        grew = browser.execute_script(LEN_JS).to_i - len0
        heard = InputReadinessGate.probe_once(browser, timeout: 0.6)
        warner.call("ALT_INJECT step=#{name} action=#{acted} log_grew=#{grew} cdp_shift_heard=#{heard} doc=#{before['docId']}")
      end
    rescue StandardError => e
      warner.call("ALT_INJECT error=#{e.class}")
    ensure
      # The probe turns focus emulation on; turn it back off so the page keeps
      # its real focus state after the diagnostics run.
      begin
        browser.execute_cdp("Emulation.setFocusEmulationEnabled", enabled: false)
      rescue StandardError
        nil
      end
    end

    def processes(tag, warner)
      lines = `ps -eo pid,ppid,stat,pcpu,pmem,nlwp,etimes,wchan:18,args --sort=-pcpu 2>&1`.lines
      lines.select { |l| l.include?("chrome") || l.include?("PID") }.first(14).each do |l|
        warner.call("DIAG_CAPTURE #{tag} ps #{l.strip[0, 200]}")
      end
      lines.each do |l|
        pid = l.split[0]
        next unless pid&.match?(/\A\d+\z/) && l.include?("--type=renderer")

        threads = Dir["/proc/#{pid}/task/*"].filter_map do |dir|
          stat = File.read("#{dir}/stat")
          name = stat[/\((.*)\)/, 1]
          state = stat.sub(/\A.*\) /, "").split.first
          "#{name}:#{state}"
        rescue SystemCallError
          nil
        end
        by_state = threads.group_by { |t| t.split(":").last }.transform_values(&:count)
        busy = threads.reject { |t| t.end_with?(":S") }.first(8)
        warner.call("DIAG_CAPTURE #{tag} renderer pid=#{pid} threads=#{threads.size} states=#{by_state} not_sleeping=#{busy}")
      end
    rescue StandardError => e
      warner.call("DIAG_CAPTURE #{tag} ps_error=#{e.class}")
    end

    def cdp(browser, tag, warner)
      guarded(tag, "page", warner) do
        out = Timeout.timeout(CDP_BUDGET) { browser.execute_async_script("var done = arguments[arguments.length - 1]; #{JS}.then(done);") }
        out.to_s[0, 400]
      end
      guarded(tag, "metrics", warner) do
        browser.execute_cdp("Performance.enable")
        keep = %w[Timestamp TaskDuration ScriptDuration LayoutDuration RecalcStyleDuration JSHeapUsedSize Nodes Documents Frames]
        Array(browser.execute_cdp("Performance.getMetrics")["metrics"]).select { |m| keep.include?(m["name"]) }
          .map { |m| "#{m['name']}=#{m['value'].to_f.round(3)}" }.join(" ")
      end
      guarded(tag, "processinfo", warner) do
        Array(browser.execute_cdp("SystemInfo.getProcessInfo")["processInfo"]).map { |p| "#{p['type']}:#{p['id']}:cpu=#{p['cpuTime']}" }.join(" ")
      end
      guarded(tag, "targets", warner) do
        Array(browser.execute_cdp("Target.getTargets")["targetInfos"]).map { |t| "#{t['type']}:#{t['attached']}" }.join(",")
      end
    end

    def guarded(tag, what, warner)
      result = Timeout.timeout(CDP_BUDGET) { yield }
      warner.call("DIAG_CAPTURE #{tag} #{what} #{result.to_s[0, 400]}")
    rescue StandardError, Timeout::Error => e
      warner.call("DIAG_CAPTURE #{tag} #{what} error=#{e.class}")
    end
  end
end
