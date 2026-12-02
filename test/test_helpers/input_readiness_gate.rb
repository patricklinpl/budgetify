require "json"
require "fileutils"
require "time"

# Test harness only. Before the first real input on a young document, verify the
# session's input pipeline delivers a trusted event end to end: dispatch one
# benign Shift keydown/keyup through CDP (the same path chromedriver's own input
# uses) and wait until the document-start capture listener logs it. A session
# that cannot deliver the probe raises NotReady ("session input pipeline not
# ready") instead of letting a test type or click into a pipeline that silently
# drops acknowledged input (the input-loss family: every measured CI instance
# happened within the first ~19 seconds of the Chrome session).
#
# Why a probe and not a sleep: the failure window is bounded by session age, not
# by a fixed duration. The probe waits on the actual readiness signal (the event
# arrived at the document), so a healthy session pays one round trip per young
# document and an unready one is held only until it delivers or is named loudly.
#
# Why Shift: a modifier-only keydown/keyup produces no text input and no focus,
# selection or scroll change, and every app keydown handler guards on specific
# keys (Escape/Enter/Arrows/Home/End/z+y with meta/ctrl; verified 2026-12-02),
# so the probe cannot alter app state.
#
# Every probe is logged (GATE_PROBE line on the job log, plus a JSONL row in
# tmp/diagnostics/input_readiness.jsonl for the diagnostics artifact) with
# session age, document age, probe latency and outcome, on green runs too, so
# the young-session hypothesis is tested by data even when nothing fails.
module InputReadinessGate
  SESSION_WINDOW = 30.0 # seconds after session boot during which young documents are probed
  PROBE_TIMEOUT = 2.0   # how long one probe waits for the event to arrive
  PROBE_PAUSE = 0.02    # poll interval inside one probe

  class NotReady < StandardError; end

  PRE_JS = <<~JS.freeze
    return (function () {
      if (!window.__inputLogInstalled) return JSON.stringify({ installed: false });
      return JSON.stringify({ installed: true, len: window.__inputLog.length,
        docId: window.__docId || null, docAgeMs: Math.round(performance.now()) });
    })();
  JS

  SEEN_JS = <<~JS.freeze
    return (function () {
      if (!window.__inputLog) return false;
      return window.__inputLog.slice(%<len>d).some(function (e) {
        return e.indexOf("keydown Shift") >= 0;
      });
    })();
  JS

  DISPATCH = [
    { type: "rawKeyDown", windowsVirtualKeyCode: 16, key: "Shift", code: "ShiftLeft" },
    { type: "keyUp", windowsVirtualKeyCode: 16, key: "Shift", code: "ShiftLeft" }
  ].freeze

  Session = Struct.new(:boot, :docs)

  # Wraps the native element's click and send_keys. The probe runs before the
  # command; a passed probe is never repeated for the same document.
  module GateHook
    def click(*args, **kwargs, &block)
      InputReadinessGate.ensure_ready
      super
    end

    def send_keys(*args)
      InputReadinessGate.ensure_ready
      super
    end
  end

  class << self
    def install
      return if Selenium::WebDriver::Element.ancestors.include?(GateHook)

      Selenium::WebDriver::Element.prepend(GateHook)
    end

    # Remember the browser for GateHook and note when the session booted. Called
    # from every system test setup; the first call's clock reading stands.
    def arm(browser, clock: mono)
      return unless browser.respond_to?(:execute_cdp)

      sessions[browser] ||= Session.new(clock.call, {})
    end

    def disarm
      @sessions = {}
    end

    # Probes when the armed session is young and the current document has not
    # passed a probe yet. No-op without an armed browser.
    def ensure_ready(warner: method(:warn), clock: mono, sleeper: method(:sleep), recorder: nil)
      browser, session = armed_session
      return unless session

      age = clock.call - session.boot
      return if age > SESSION_WINDOW

      pre = begin
        JSON.parse(browser.execute_script(PRE_JS).to_s)
      rescue StandardError => e
        warner.call("GATE_PROBE outcome=error detail=#{e.class}")
        return
      end
      unless pre["installed"]
        warner.call("GATE_PROBE outcome=no-capture session_age_s=#{format('%.2f', age)}")
        return
      end
      return if pre["docId"] && session.docs[pre["docId"]]

      probe(browser, session, pre, age, warner: warner, clock: clock, sleeper: sleeper, recorder: recorder)
    end

    private

    def probe(browser, session, pre, age, warner:, clock:, sleeper:, recorder:)
      started = clock.call
      begin
        DISPATCH.each { |event| browser.execute_cdp("Input.dispatchKeyEvent", **event) }
      rescue StandardError => e
        warner.call("GATE_PROBE outcome=error detail=#{e.class}")
        return
      end
      ok = false
      loop do
        ok = browser.execute_script(format(SEEN_JS, len: pre["len"].to_i)) == true
        break if ok

        left = PROBE_TIMEOUT - (clock.call - started)
        break unless left.positive?

        sleeper.call([ PROBE_PAUSE, left ].min)
      end
      latency_ms = ((clock.call - started) * 1000).round
      doc_age_s = pre["docAgeMs"].to_f / 1000
      session.docs[pre["docId"]] = true if ok && pre["docId"]
      line = "GATE_PROBE outcome=#{ok ? 'pass' : 'fail'} session_age_s=#{format('%.2f', age)} " \
             "doc_age_s=#{format('%.2f', doc_age_s)} latency_ms=#{latency_ms}"
      warner.call(line)
      (recorder || method(:record)).call(ok: ok, session_age_s: age.round(2),
                                         doc_age_s: doc_age_s.round(2), latency_ms: latency_ms)
      return if ok

      raise NotReady, "session input pipeline not ready: trusted Shift probe was not delivered within " \
                      "#{PROBE_TIMEOUT}s (session age #{format('%.2f', age)}s, doc age #{format('%.2f', doc_age_s)}s). " \
                      "Input on this document would be dropped."
    end

    def record(fields)
      dir = Rails.root.join("tmp/diagnostics")
      FileUtils.mkdir_p(dir)
      File.open(dir.join("input_readiness.jsonl"), "a") do |f|
        f.puts(JSON.generate({ ts: Time.now.utc.iso8601 }.merge(fields)))
      end
    rescue StandardError
      nil
    end

    def armed_session
      entry = sessions.first
      entry ? [ entry[0], entry[1] ] : nil
    end

    def sessions
      @sessions ||= {}
    end

    def mono
      -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
    end
  end
end

# Guard comment: keeps the web editor from re-indenting the final line on bulk fill.
