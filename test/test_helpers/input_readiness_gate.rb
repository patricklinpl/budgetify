require "json"
require "fileutils"
require "time"

# Test harness only. Telemetry probe: on every document the session loads, with
# no session-age limit, dispatch one benign Shift keydown/keyup through CDP (the
# same path chromedriver's own input uses) before the first real input and record
# whether the document-start capture listener logged it. It NEVER raises: a
# failed probe is a GATE_PROBE outcome=fail line plus a JSONL row in
# tmp/diagnostics/input_readiness.jsonl. The verdict that fails a test belongs to
# InputDeliveryDetector, which checks every real input after it is sent.
#
# Why Shift: a modifier-only keydown/keyup produces no text input and no focus,
# selection or scroll change, and every app keydown handler guards on specific
# keys (verified 2026-12-02), so the probe cannot alter app state.
#
# Install order matters: InputDeliveryDetector's hook must be prepended BEFORE
# GateHook so the gate (outermost) probes first and the detector's snapshot
# excludes the probe's own Shift entries.
module InputReadinessGate
  PROBE_TIMEOUT = 2.0   # how long one probe waits for the event to arrive
  PROBE_PAUSE = 0.02    # poll interval inside one probe
  SETTLE_TIMEOUT = 2.0  # bounded wait for one fresh document to report settled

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

  SETTLED_JS = <<~JS.freeze
    return (function () {
      if (!window.__inputLogInstalled) return "boot";
      var d = window.__docId || "none";
      if (document.readyState !== "complete") return "loading:" + d;
      var life = window.__lifecycle || [];
      for (var i = 0; i < life.length; i++) {
        if (life[i].indexOf("turbo:load") >= 0 || life[i].indexOf("pageshow") >= 0) return "settled:" + d;
      }
      return "loading:" + d;
    })();
  JS

  DISPATCH = [
    { type: "rawKeyDown", windowsVirtualKeyCode: 16, key: "Shift", code: "ShiftLeft" },
    { type: "keyUp", windowsVirtualKeyCode: 16, key: "Shift", code: "ShiftLeft" }
  ].freeze

  Session = Struct.new(:boot, :docs, :settled)

  # Wraps the native element's click and send_keys. The probe runs before the
  # command; a passed probe is never repeated for the same document.
  module GateHook
    def click(*args, **kwargs, &block)
      InputReadinessGate.ensure_ready
      super
    end

    def send_keys(*args)
      InputReadinessGate.ensure_ready(element: self)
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

      sessions[browser] ||= Session.new(clock.call, {}, {})
    end

    def disarm
      @sessions = {}
    end

    # Probes when the current document has not passed a probe yet. No-op without an armed browser.
    def ensure_ready(element: nil, warner: method(:warn), clock: mono, sleeper: method(:sleep), recorder: nil)
      browser, session = armed_session
      return unless session

      age = clock.call - session.boot

      wait_for_settle(browser, where: "pre-input", warner: warner, clock: clock, sleeper: sleeper)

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
      return unless element

      editable_probe(browser, session, element, pre["docId"], age, warner: warner, clock: clock, sleeper: sleeper, recorder: recorder)
    end

    def armed_browser
      entry = armed_session
      entry && entry[0]
    end

    # One-shot benign Shift probe on the current document; true when the
    # document-start capture hears it within `timeout` seconds. Telemetry only.
    def probe_once(browser, timeout: PROBE_TIMEOUT, clock: mono, sleeper: method(:sleep))
      pre = JSON.parse(browser.execute_script(PRE_JS).to_s)
      return false unless pre["installed"]

      started = clock.call
      DISPATCH.each { |event| browser.execute_cdp("Input.dispatchKeyEvent", **event) }
      loop do
        return true if browser.execute_script(format(SEEN_JS, len: pre["len"].to_i)) == true

        left = timeout - (clock.call - started)
        return false unless left.positive?

        sleeper.call([ PROBE_PAUSE, left ].min)
      end
    rescue StandardError
      false
    end

    # True when the given document id is no longer the current document (or the
    # page cannot be read at all).
    def document_gone?(browser, doc_id)
      cur = JSON.parse(browser.execute_script(PRE_JS).to_s)
      !cur["installed"] || cur["docId"] != doc_id
    rescue StandardError
      true
    end

    # EXPERIMENT (settle-sync branch): pace harness actions against the
    # fresh-document input-loss race. Wait, bounded, until the current document
    # reports readyState complete AND the capture has logged turbo:load or
    # pageshow for it. Each document waits at most once; a timeout only warns
    # and proceeds, so a wedged document stays countable instead of hanging the
    # suite.
    def wait_for_settle(browser, where:, warner: method(:warn), clock: mono, sleeper: method(:sleep))
      session = sessions[browser]
      return unless session

      started = clock.call
      waited = false
      loop do
        raw = begin
          browser.execute_script(SETTLED_JS).to_s
        rescue StandardError
          "error"
        end
        verdict, doc_id = raw.split(":", 2)
        return if verdict == "boot" || verdict == "error"
        return if doc_id && session.settled.key?(doc_id)
        break if verdict == "settled"

        left = SETTLE_TIMEOUT - (clock.call - started)
        unless left.positive?
          session.settled[doc_id] = true if doc_id
          warner.call("SETTLE outcome=timeout where=#{where} doc=#{doc_id} waited_s=#{format('%.2f', clock.call - started)}")
          return
        end
        waited = true
        sleeper.call([ PROBE_PAUSE, left ].min)
      end
      session.settled[doc_id] = true if doc_id
      warner.call("SETTLE outcome=waited where=#{where} doc=#{doc_id} waited_s=#{format('%.2f', clock.call - started)}") if waited
    rescue StandardError
      nil
    end

    def session_age(clock: mono)
      _browser, session = armed_session
      session ? (clock.call - session.boot).round(2) : nil
    end

    private

    def probe(browser, session, pre, age, warner:, clock:, sleeper:, recorder:, path: "body")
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
      line = "GATE_PROBE path=#{path} outcome=#{ok ? 'pass' : 'fail'} session_age_s=#{format('%.2f', age)} " \
             "doc_age_s=#{format('%.2f', doc_age_s)} latency_ms=#{latency_ms}"
      warner.call(line)
      (recorder || method(:record)).call(ok: ok, session_age_s: age.round(2),
                                         doc_age_s: doc_age_s.round(2), latency_ms: latency_ms, path: path)
      # Telemetry only: the post-input detector (InputDeliveryDetector) owns the raise.
    end

    # Diagnostic (experiment branches): when the impending input is send_keys
    # on an editable element, focus it and run a second benign Shift probe
    # through the editable path. A whole-document wedge (sub-case A) fails both
    # probes; a dead editable/IME path with a live document (sub-case B) passes
    # on body and fails here. Telemetry only.
    def editable_probe(browser, session, element, doc_id, age, warner:, clock:, sleeper:, recorder:)
      return unless editable?(element)

      begin
        browser.execute_script("arguments[0].focus();", element)
        pre = JSON.parse(browser.execute_script(PRE_JS).to_s)
      rescue StandardError => e
        warner.call("GATE_PROBE path=editable outcome=error detail=#{e.class}")
        return
      end
      return unless pre["installed"] && pre["docId"] == doc_id

      probe(browser, session, pre, age, warner: warner, clock: clock, sleeper: sleeper, recorder: recorder, path: "editable")
    end

    def editable?(element)
      tag = element.tag_name.to_s.downcase
      %w[input textarea].include?(tag) || element.attribute("contenteditable").to_s == "true"
    rescue StandardError
      false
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
