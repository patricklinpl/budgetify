require "test_helper"
require_relative "test_helpers/chromedriver_timeline"
require_relative "test_helpers/chrome_reset_compat"
require_relative "test_helpers/focus_before_keys"
require_relative "test_helpers/focus_emulation"
require_relative "test_helpers/input_readiness_gate"
require_relative "test_helpers/input_delivery_detector"
require_relative "test_helpers/failure_report"

class ApplicationSystemTestCase < ActionDispatch::SystemTestCase
  DESKTOP_WINDOW = [ 1400, 1400 ].freeze
  # Diagnostics only (see ChromedriverTimeline): on CI the driver writes its own
  # verbose log to a private temp file; only a sanitized timing skeleton of it is
  # ever printed, and only for a failed test. No wait, retry or classification.
  # FailureReport.chrome_args is empty unless DIAG_CHROME_LOG=1 (CI): it asks Chrome
  # to write its own log into the diagnostics directory. Diagnostics only.
  #
  # Chrome's password manager is off (#306). Every system test signs in through
  # the real form as one@example.com / "password", and after that login Chrome
  # sends the pair to Google's leak check (passwordsleakcheck-pa.googleapis.com).
  # When the answer flags it, Chrome opens a "Change your password" dialog over
  # the tab, and the page silently stops receiving trusted clicks and keys while
  # scripts keep running: the lost-input NotReady failures. Whether a runner gets
  # an answer or a 429 depends on Google's rate limiter, which is why the
  # failures came in bursts. The tests never use the password manager.
  CHROME_PREFS = {
    "profile.password_manager_leak_detection" => false,
    "credentials_enable_service" => false,
    "profile.password_manager_enabled" => false
  }.freeze

  driven_by :selenium, using: :headless_chrome, screen_size: DESKTOP_WINDOW,
            options: ChromedriverTimeline.driver_options do |driver_option|
    CHROME_PREFS.each { |name, value| driver_option.add_preference(name, value) }
    FailureReport.chrome_args.each { |arg| driver_option.add_argument(arg) }
  end

  if ChromedriverTimeline.enabled?
    ActiveSupport::Testing::Parallelization.after_fork_hook { |worker| ChromedriverTimeline.after_fork(worker) }
    Minitest.after_run { ChromedriverTimeline.cleanup }
  end

  # Diagnostics only: record the outgoing and freshly committed document's
  # settle state around every visit. No waiting, no pacing, no behavior change
  # (see InputReadinessGate.observe_settle).
  def visit(*args, **kwargs)
    if (b = InputReadinessGate.armed_browser)
      InputReadinessGate.observe_settle(b, where: "pre-visit")
    end
    super
    if (b = InputReadinessGate.armed_browser)
      InputReadinessGate.observe_settle(b, where: "post-visit")
    end
  end

  # Named proof captures belong in ignored storage, not the checkout root.
  # Rails' automatic failure captures use page.save_screenshot with their own
  # absolute paths, so CI keeps collecting them from tmp/screenshots.
  def save_screenshot(path = nil, **options)
    path = Rails.root.join("tmp/proof_screenshots", path).to_s if path && Pathname.new(path).relative?
    super(path, **options)
  end

  def before_setup
    @driver_log_mark = ChromedriverTimeline.enabled? ? ChromedriverTimeline.mark : nil
    # Plain counter for the failure report (position of this test in the process).
    ApplicationSystemTestCase.test_position = ApplicationSystemTestCase.test_position.to_i + 1
    @test_position = ApplicationSystemTestCase.test_position
    super
  end

  class << self
    attr_accessor :test_position, :browser_versions
  end

  # Diagnostics only (FailureReport): remember the browser for the input hook and
  # print the versions once per process. No CDP call, no wait.
  setup do
    FailureReport.reset_inputs(page.driver.browser) if FailureReport.enabled?
    FailureReport.install_hook
    FailureReport.install_key_stamp
    if FailureReport.enabled? && @test_position == 1
      versions = browser_versions
      warn "RUN_INFO seed=#{Minitest.seed} chrome=#{versions[:chrome]} chromedriver=#{versions[:chromedriver]}"
    end
  rescue StandardError => e
    warn "FAILURE_REPORT setup unavailable: #{e.class}"
  end

  def browser_versions
    ApplicationSystemTestCase.browser_versions ||= begin
      caps = page.driver.browser.capabilities
      { chrome: caps.browser_version, chromedriver: caps["chrome"]&.fetch("chromedriverVersion", nil).to_s.split(" ").first }
    end
  end

  # Every system test signs in through the real form, and sessions#create is
  # rate limited to 10 per 3 minutes per process (the counter lives in the
  # test process's memory cache). Start each test with an empty cache so the
  # order of tests and the number of UI logins never trip that limit. Test
  # only: the production limit is unchanged, and the dedicated rate-limit
  # test in sessions_controller_test still exercises it.
  setup { Rails.cache.clear }

  # The browser window survives between tests. A test that resizes it to phone
  # width (390px) left the next test at that width, where the desktop layout
  # assertions (.app-shell-plan-name and others) fail depending on test order.
  # Every test starts at the configured desktop size; phone tests resize inside
  # the test as before.
  setup do
    window = page.driver.browser.manage.window
    before = window.size
    window.resize_to(*DESKTOP_WINDOW)
    after = window.size
    (@window_trace ||= []) << { before: [ before.width, before.height ], after: [ after.width, after.height ] }
  end

  # One CDP registration per browser session (Capybara reuses a single browser
  # for the whole process; reset! only navigates to about:blank). The script id
  # is kept so the registration is removed at exit and re-made only when the
  # browser object changes. Setup never raises: a failed registration is
  # warned once and install_input_log falls back to a per-document install.
  class << self
    attr_accessor :input_capture
  end

  setup { register_input_capture }
  setup { register_animation_kill }

  # Experiment, not a fix: ask the browser to activate its page once per test, in
  # setup, after the window is sized and the capture is registered and before any
  # test step or login. One CDP call per test, never per gesture, no wait and no
  # retry. Success is silent. A failure never fails the test: the first one is
  # warned with the error class only, and the test runs as before. Every call of
  # the method is counted before the CDP call (page_activation_calls counts method
  # calls, so a direct call from a test counts too), failures are counted in the
  # rescue, and the tally is printed once at exit only when there was a failure.
  class << self
    attr_accessor :page_activation_warned, :focus_emulation_warned
    attr_writer :page_activation_calls, :page_activation_failures

    def page_activation_calls = @page_activation_calls || 0
    def page_activation_failures = @page_activation_failures || 0
  end

  # Input delivery (see InputReadinessGate and InputDeliveryDetector). The gate is
  # telemetry only: before the first real input on each document it probes that
  # the session delivers a trusted event and logs GATE_PROBE, never raising. The
  # detector checks every real click and send_keys afterwards and raises NotReady
  # when the page capture never logged it. Test harness only; no app code.
  setup do
    InputDeliveryDetector.install # before the gate: the gate must be outermost
    InputReadinessGate.install
    InputReadinessGate.arm(page.driver.browser)
  rescue StandardError => e
    warn "INPUT_GATE setup unavailable: #{e.class}"
  end

  setup { activate_page }

  def activate_page
    ApplicationSystemTestCase.page_activation_calls += 1
    # [engineering] Report the page as focused regardless of the runner's real window focus
    # (see FocusEmulation); a refusal is warned once and the test runs as before.
    unless FocusEmulation.enable(page.driver.browser) || ApplicationSystemTestCase.focus_emulation_warned
      ApplicationSystemTestCase.focus_emulation_warned = true
      warn "FOCUS_EMULATION unavailable"
    end
    page.driver.browser.execute_cdp("Page.bringToFront")
  rescue StandardError => e
    ApplicationSystemTestCase.page_activation_failures += 1
    return if ApplicationSystemTestCase.page_activation_warned

    ApplicationSystemTestCase.page_activation_warned = true
    warn "PAGE_ACTIVATION unavailable: #{e.class.name}"
  end

  Minitest.after_run do
    if ApplicationSystemTestCase.page_activation_failures.positive?
      begin
        warn "PAGE_ACTIVATION tally method_calls=#{ApplicationSystemTestCase.page_activation_calls} failures=#{ApplicationSystemTestCase.page_activation_failures}"
      rescue StandardError
        nil
      end
    end
  end

  Minitest.after_run do
    reg = ApplicationSystemTestCase.input_capture
    if reg && reg[:script_id]
      begin
        reg[:browser].execute_cdp("Page.removeScriptToEvaluateOnNewDocument", identifier: reg[:script_id])
      rescue StandardError
        nil
      end
    end
  end

  class << self
    attr_accessor :animation_kill
  end

  def register_input_capture
    browser = page.driver.browser
    reg = ApplicationSystemTestCase.input_capture
    return if reg && reg[:browser].equal?(browser)

    id = browser.execute_cdp("Page.addScriptToEvaluateOnNewDocument", source: INPUT_LOG_JS)["identifier"]
    ApplicationSystemTestCase.input_capture = { browser: browser, script_id: id }
  rescue StandardError => e
    ApplicationSystemTestCase.input_capture = { browser: browser, script_id: nil, error: e.class.name }
    warn "INPUT_CAPTURE registration unavailable: #{e.class}"
  end

  # Dialog and details open animations move click coordinates between
  # Capybara's find and Chrome's dispatch; Turbo/Stimulus re-renders can
  # detach the node entirely ("Node with given id does not belong to the
  # document"). That race is the lost-input flake: the events land where the
  # control used to be, or nowhere, and the page never logs them. System
  # tests assert outcomes, not animation frames, so every document runs
  # without transitions and animations from the start.
  DISABLE_ANIMATIONS_JS = <<~'JS'
    (function () {
      try {
        var apply = function () {
          if (document.getElementById("__no_anim")) return;
          var style = document.createElement("style");
          style.id = "__no_anim";
          style.textContent = "*, *::before, *::after { transition: none !important; animation: none !important; }";
          (document.head || document.documentElement).appendChild(style);
        };
        if (document.head) apply(); else document.addEventListener("DOMContentLoaded", apply, { once: true });
      } catch (e) { /* never throw into the page */ }
    })();
  JS

  def register_animation_kill
    browser = page.driver.browser
    reg = ApplicationSystemTestCase.animation_kill
    return if reg && reg[:browser].equal?(browser)

    id = browser.execute_cdp("Page.addScriptToEvaluateOnNewDocument", source: DISABLE_ANIMATIONS_JS)["identifier"]
    ApplicationSystemTestCase.animation_kill = { browser: browser, script_id: id }
  rescue StandardError => e
    ApplicationSystemTestCase.animation_kill = { browser: browser, script_id: nil, error: e.class.name }
    warn "DISABLE_ANIMATIONS registration unavailable: #{e.class}"
  end

  INPUT_CAPTURE_READ_JS = <<~JS.freeze
    (() => JSON.stringify({
      docId: window.__docId || null,
      installed: !!window.__inputLogInstalled,
      error: window.__inputLogError || null,
      now: Math.round(performance.now()),
      origin: Math.round(performance.timeOrigin),
      ready: document.readyState,
      focus: document.hasFocus(),
      visibility: document.visibilityState,
      active: window.__inputLogToken ? window.__inputLogToken(document.activeElement) : null,
      inputLog: window.__inputLog || [],
      inputDropped: window.__inputLogDropped || 0,
      lifecycle: window.__lifecycle || [],
      lifecycleDropped: window.__lifecycleDropped || 0
    }))()
  JS

  INPUT_CAPTURE_BYTES = 6000
  INPUT_CAPTURE_ENTRY = 120

  # Failed tests only. Reads the bounded page-side log and prints it to stderr.
  # Isolation: reads under a short timeout, never touches failures or the
  # exception, rescues only StandardError (Timeout::Error included) and reports
  # the class name. Entries are re-sanitized here (printable ASCII, 120 chars)
  # and the newest entries are kept within INPUT_CAPTURE_BYTES per list.
  def report_input_capture
    return unless failures.any?

    reg = ApplicationSystemTestCase.input_capture
    raw = Timeout.timeout(5) { page.evaluate_script(INPUT_CAPTURE_READ_JS) }
    data = JSON.parse(raw)
    report = {
      registration: reg.nil? ? "none" : (reg[:script_id] ? "cdp" : "failed"),
      docId: data["docId"].to_s[0, 8], installed: data["installed"] == true, error: data["error"].to_s[0, 20],
      now: data["now"].to_i, origin: data["origin"].to_i, ready: data["ready"].to_s[0, 12], focus: data["focus"] == true,
      visibility: data["visibility"].to_s[0, 12], active: bounded_capture_entry(data["active"]),
      inputDropped: data["inputDropped"].to_i, lifecycleDropped: data["lifecycleDropped"].to_i
    }
    report[:inputLog], report[:inputOmitted] = newest_within_bytes(data["inputLog"])
    report[:lifecycle], report[:lifecycleOmitted] = newest_within_bytes(data["lifecycle"])
    warn "INPUT_CAPTURE test=#{self.class}##{name} #{JSON.generate(report)}"
  rescue StandardError => e
    warn "INPUT_CAPTURE unavailable: #{e.class}"
  end

  def bounded_capture_entry(value)
    value.to_s.gsub(/[^\x20-\x7e]/, "?")[0, INPUT_CAPTURE_ENTRY]
  end

  def newest_within_bytes(entries)
    list = Array(entries).map { |entry| bounded_capture_entry(entry) }
    kept = []
    used = 0
    list.reverse_each do |entry|
      break if used + entry.bytesize + 4 > INPUT_CAPTURE_BYTES

      kept.unshift(entry)
      used += entry.bytesize + 4
    end
    [ kept, list.size - kept.size ]
  end

  # Observation only, for the intermittent driver error "Node with given id
  # does not belong to the document" (seen in several different system tests).
  # The original error is untouched and still fails the test. When a test
  # ended with that error, print to stderr what the stripped backtrace hides
  # (the test-file frames of the raw backtrace) and a small bounded snapshot of
  # the page at that moment. Synthetic test data only; no retry, no rescue.
  NODE_LOST_MESSAGE = "Node with given id does not belong to the document".freeze

  def before_teardown
    report_lost_node
    report_driver_timeline
    report_input_capture
    report_failure
    report_pass_control
    report_pass_registry
  ensure
    super
  end

  # Failed tests only, only when DIAG_ARTIFACT_DIR is set. Prints the summary and
  # writes the full record (summary, browser state now, full input capture, the
  # recent inputs) to the diagnostics directory. Runs after the test body, so it
  # cannot change what the test did. A failure here is only warned.
  def report_failure
    return unless FailureReport.enabled? && failures.any?

    error = failures.first.respond_to?(:error) ? failures.first.error : failures.first
    versions = browser_versions
    summary = FailureReport.summary(
      test_id: "#{self.class}##{name}", position: @test_position, seed: Minitest.seed,
      versions: versions, error: error, backtrace: error.backtrace,
      location: (method(name).source_location rescue nil)
    )
    warn FailureReport.summary_lines(summary).join("\n")
    driver_tail = failure_driver_tail
    warn driver_tail.map { |l| "FAILURE_DRIVER_TAIL #{l}" }.join("\n") if driver_tail.any?
    capture = begin
      JSON.parse(Timeout.timeout(5) { page.evaluate_script(INPUT_CAPTURE_READ_JS) })
    rescue StandardError => e
      { unavailable: e.class.name }
    end
    state_at_failure = FailureReport.browser_state(page.driver.browser)
    warn FailureReport.failure_lines(capture, state_at_failure, FailureReport.keys).join("\n")
    canary = FailureReport.canary(page.driver.browser)
    warn "FAILURE_CANARY test=#{self.class}##{name} outcome=#{canary}"
    cdp_counts = FailureReport.input_cdp_counts(ChromedriverTimeline.enabled? ? ChromedriverTimeline.current_path : nil)
    warn FailureReport.input_cdp_line(cdp_counts, session: FailureReport.session_id(page.driver.browser))
    path = FailureReport.write(@test_position, "#{self.class}##{name}", {
      summary: summary, browser_state_at_failure: state_at_failure,
      window_trace: @window_trace, input_capture: capture, recent_inputs: FailureReport.inputs,
      driver_tail: driver_tail, canary_at_failure: canary, input_cdp_counts: cdp_counts
    })
    warn "FAILURE_SUMMARY record=#{path}" if path
  rescue StandardError => e
    warn "FAILURE_REPORT unavailable: #{e.class}"
  end

  # The newest ChromeDriver log records of this test, for the failure report. Read
  # only; empty when the driver log is not enabled.
  def failure_driver_tail
    return [] unless @driver_log_mark

    ChromedriverTimeline.tail(ChromedriverTimeline.current_path, from: @driver_log_mark)
  rescue StandardError
    []
  end

  # Passing tests, only with DIAG_PASS_CONTROL=1: one line with the counts of the
  # events the page-side capture saw, so a log shows the capture works. One read
  # after the test body, nothing else.
  PASS_CONTROL_JS = <<~JS.freeze
    (() => {
      const log = window.__inputLog || [];
      const count = (kind) => log.filter((entry) => new RegExp("ms " + kind + " ").test(entry)).length;
      return JSON.stringify({ docId: window.__docId || null, installed: !!window.__inputLogInstalled,
        keydown: count("keydown"), input: count("input"), click: count("click"), entries: log.length });
    })()
  JS

  def report_pass_control
    return unless FailureReport.pass_control? && failures.empty?

    data = JSON.parse(Timeout.timeout(5) { page.evaluate_script(PASS_CONTROL_JS) })
    warn "INPUT_OK test=#{self.class}##{name} pos=#{@test_position} doc=#{data['docId'].to_s[0, 8]} installed=#{data['installed']} keydown=#{data['keydown']} input=#{data['input']} click=#{data['click']} entries=#{data['entries']}"
  rescue StandardError => e
    warn "INPUT_OK unavailable: #{e.class}"
  end

  # Passing tests: the green baseline for
  # FAILURE_PAGE (focus, active element, keydown count, CDP targets and window
  # bounds) on every passing test, so a lost-input failure can be compared with
  # the green shape of the same run. One read after the test body, nothing else.
  def report_pass_registry
    return unless FailureReport.pass_registry? && failures.empty?

    capture = begin
      JSON.parse(Timeout.timeout(5) { page.evaluate_script(INPUT_CAPTURE_READ_JS) })
    rescue StandardError => e
      { unavailable: e.class.name }
    end
    browser = begin
      page.driver.browser
    rescue StandardError
      nil
    end
    return warn "PASS_PAGE unavailable: no browser" unless browser

    state = FailureReport.browser_state(browser)
    warn FailureReport.pass_line("#{self.class}##{name}", capture, state)
  rescue StandardError => e
    warn "PASS_PAGE unavailable: #{e.class}"
  end

  # Failed tests only. Prints the sanitized skeleton of the driver log written
  # during this test; the real failure is reported by minitest as before.
  def report_driver_timeline
    return unless @driver_log_mark && failures.any?

    result = ChromedriverTimeline.skeleton(ChromedriverTimeline.current_path, from: @driver_log_mark)
    warn ChromedriverTimeline.report("#{self.class}##{name}", result)
  rescue StandardError => e
    warn "CHROMEDRIVER_TIMELINE unavailable: #{e.class}"
  end

  def report_lost_node
    lost = failures.filter_map { |f| f.error if f.respond_to?(:error) && f.error.message.to_s.include?(NODE_LOST_MESSAGE) }.first
    if lost
      frames = lost.backtrace.to_a
      snapshot = begin
        page.evaluate_script(<<~JS)
          (() => JSON.stringify({
            path: location.pathname,
            readyState: document.readyState,
            visibility: document.visibilityState,
            title: document.title,
            heading: (document.querySelector("h1") || {}).textContent,
            text: document.body ? document.body.innerText.replace(/\s+/g, " ").slice(0, 300) : null,
            elementCount: document.getElementsByTagName("*").length,
            turboVisiting: document.documentElement.hasAttribute("data-turbo-preview") || document.documentElement.hasAttribute("aria-busy")
          }))()
        JS
      rescue => e
        "page snapshot unavailable: #{e.class}"
      end
      warn "NODE_LOST_DIAGNOSTIC test=#{self.class}##{name} error=#{lost.class}"
      warn "NODE_LOST_DIAGNOSTIC test-frames:\n#{frames.grep(%r{/test/|^test/}).first(15).join("\n")}"
      warn "NODE_LOST_DIAGNOSTIC raw-frames-total=#{frames.size} all-frames(bounded 40):\n#{frames.first(40).join("\n")}"
      warn "NODE_LOST_DIAGNOSTIC lifecycle=#{lost_node_lifecycle(lost)}"
      warn "NODE_LOST_DIAGNOSTIC doc-state=#{doc_state}"
      warn "NODE_LOST_DIAGNOSTIC page=#{snapshot}"
    end
  rescue => e
    warn "NODE_LOST_DIAGNOSTIC unavailable: #{e.class}"
  end

  # Where in the test lifecycle the error was raised, from state the test
  # object already holds. Bounded, no retry, no rescue of the original error.
  def lost_node_lifecycle(error)
    {
      failure_count: failures.size,
      current_url: (page.current_url rescue "unavailable"),
      window_handles: (page.driver.browser.window_handles.size rescue "unavailable"),
      click_trace_entries: (@click_trace || []).size,
      window_trace_entries: (@window_trace || []).size,
      error_cause: error.cause&.class&.name,
      time: Time.now.utc.iso8601(3)
    }.to_json
  rescue => e
    "unavailable: #{e.class}"
  end

  SHELL_STATE_JS = <<~JS
    (() => {
      const shell = document.querySelector("[data-controller~=app-shell]");
      const names = [...document.querySelectorAll(".app-shell-plan-name")].map((el) => {
        const cs = getComputedStyle(el), r = el.getBoundingClientRect();
        return { text: el.textContent.trim(), display: cs.display, visibility: cs.visibility, rect: [r.x, r.y, r.width, r.height].map(Math.round), innerText: el.innerText };
      });
      let storage;
      try { storage = window.localStorage.getItem("budgetify.sidebarCollapsed"); } catch (e) { storage = "unavailable: " + e.name; }
      return JSON.stringify({
        href: location.pathname,
        inner: [innerWidth, innerHeight],
        outer: [outerWidth, outerHeight],
        screen: [screen.width, screen.height],
        dpr: devicePixelRatio,
        shellClass: shell ? shell.className : "no shell element",
        shellTag: shell ? shell.tagName : null,
        collapsedStorage: storage,
        media: { phone: matchMedia("(max-width: 600px)").matches, small: matchMedia("(max-width: 900px)").matches, wide: matchMedia("(max-width: 1200px)").matches },
        planNames: names,
        readyState: document.readyState
      });
    })()
  JS

  def shell_state
    page.evaluate_script(SHELL_STATE_JS)
  rescue => e
    "shell state unavailable: #{e.class}: #{e.message.to_s.lines.first&.strip}"
  end

  # Re-raises an expectation failure with the window history of this test and
  # the shell layout state (width, collapsed class, storage, computed plan name
  # visibility) appended. Observation only: the assertion is unchanged.
  def with_shell_diagnostics
    yield
  rescue Minitest::Assertion, Capybara::ExpectationNotMet => e
    raise e.class, "#{e.message}\nWindow trace: #{(@window_trace || []).to_json}\nShell state: #{shell_state}", e.backtrace
  end

  # Test-driver diagnostics for lost clicks (the recurring Cancel failure).
  # Native Selenium clicks stay as they are. Install the log before the
  # interaction; when an expectation then fails, the message carries what the
  # page saw: every pointer event with its target and time, and a snapshot of
  # the window, focus, ready state and what sits at the center of each named
  # control. That separates "the click never reached the page" (no events),
  # "it hit another element" (target differs), and "the page was not ready".
  def install_input_log
    # Idempotent: INPUT_LOG_JS does nothing when the document already has the
    # log (the per-session preload registers it before any page script runs).
    # This call only adds an ordering mark; it never resets the log.
    page.execute_script("#{INPUT_LOG_JS}\nwindow.__inputLogMark && window.__inputLogMark('manual install');")
  end

  DOC_STATE_JS = <<~JS
    (() => JSON.stringify({
      docId: window.__docId || null,
      timeOrigin: Math.round(performance.timeOrigin),
      now: Math.round(performance.now()),
      installedAt: window.__inputInstalledAt === undefined ? null : window.__inputInstalledAt,
      href: location.pathname + location.search,
      readyState: document.readyState,
      visibility: document.visibilityState,
      focus: document.hasFocus(),
      navType: (performance.getEntriesByType("navigation")[0] || {}).type || null,
      topFrame: window === window.top,
      scrollY: Math.round(scrollY),
      inner: [innerWidth, innerHeight]
    }))()
  JS

  CONTROL_STATE_JS = <<~JS
    (function (el) {
      const r = el.getBoundingClientRect();
      const cx = r.x + r.width / 2, cy = r.y + r.height / 2;
      const top = document.elementFromPoint(cx, cy);
      return JSON.stringify({
        rect: [r.x, r.y, r.width, r.height].map(Math.round),
        center: [Math.round(cx), Math.round(cy)],
        top: top ? top.tagName + " '" + (top.textContent || "").trim().slice(0, 16) + "'" + (top === el || el.contains(top) ? " (same control)" : " (DIFFERENT element)") : "none",
        connected: el.isConnected,
        scroll: [Math.round(window.scrollX), Math.round(window.scrollY)],
        inner: [window.innerWidth, window.innerHeight],
        visual: window.visualViewport ? [Math.round(window.visualViewport.offsetLeft), Math.round(window.visualViewport.offsetTop), Math.round(window.visualViewport.width), Math.round(window.visualViewport.height), window.visualViewport.scale] : null,
        dpr: window.devicePixelRatio,
        hasFocus: document.hasFocus(),
        visibility: document.visibilityState,
        activeElement: document.activeElement ? document.activeElement.tagName : "none"
      });
    })(arguments[0])
  JS

  def doc_state
    page.evaluate_script(DOC_STATE_JS)
  rescue => e
    "unavailable: #{e.class}"
  end

  # A native Selenium click with a before/after record in @click_trace:
  # document identity and lifecycle, plus the control's geometry and what sits
  # at its center. Nothing here replaces or retries the click. The after
  # record can say the node is gone, which is itself evidence (navigation).
  def diag_click(node, name)
    @click_trace ||= []
    before_control = begin
      page.evaluate_script(CONTROL_STATE_JS, node)
    rescue => e
      "unavailable: #{e.class}"
    end
    entry = { name: name, before: { doc: doc_state, control: before_control } }
    @click_trace << entry
    node.click
    entry[:after] = { doc: doc_state, control: begin
      page.evaluate_script(CONTROL_STATE_JS, node)
    rescue => e
      "unavailable: #{e.class}"
    end }
    entry[:clicked] = true
  rescue => e
    entry[:raised] = "#{e.class}: #{e.message.to_s.lines.first&.strip}" if entry
    raise
  end

  def input_diagnostics(*labels)
    json = page.evaluate_script(<<~JS)
      (() => {
        const labels = #{labels.to_json};
        const controls = labels.map((label) => {
          const el = [...document.querySelectorAll("a, button")].find((x) => x.textContent.trim() === label);
          if (!el) return label + ": not found";
          const r = el.getBoundingClientRect();
          const cx = r.x + r.width / 2, cy = r.y + r.height / 2;
          const top = document.elementFromPoint(cx, cy);
          return label + ": rect=" + [r.x, r.y, r.width, r.height].map(Math.round) + " center=" + Math.round(cx) + "," + Math.round(cy) + " top=" + (top ? top.tagName + " '" + (top.textContent || "").trim().slice(0, 16) + "'" : "none") + " offscreen=" + (cy < 0 || cy > innerHeight || cx < 0 || cx > innerWidth);
        });
        return JSON.stringify({
          path: location.pathname,
          window: [innerWidth, innerHeight],
          outer: [outerWidth, outerHeight],
          dpr: devicePixelRatio,
          focus: document.hasFocus(),
          active: document.activeElement ? document.activeElement.tagName + "#" + document.activeElement.id : "none",
          fields: [...document.querySelectorAll("input.field__input")].map((i) => i.id + "=" + JSON.stringify(i.value) + " invalid=" + i.getAttribute("aria-invalid")),
          buttons: [...document.querySelectorAll("form button")].map((b) => b.textContent.trim() + ":" + (b.disabled ? "disabled" : "enabled")),
          visibility: document.visibilityState,
          readyState: document.readyState,
          scrollY: Math.round(scrollY),
          openDialogs: document.querySelectorAll("dialog[open]").length,
          details: [...document.querySelectorAll("details")].map((d) => (d.className || "details") + " open=" + d.open),
          controls,
          // Probe-local try/catch: a throw here must not black out the rest of
          // the dump. Read it as state at failure time, after the wait expired;
          // an unconnected controller narrows the state, it does not prove why.
          stimulus: (() => {
            try {
              const app = window.Stimulus;
              if (!app) return "window.Stimulus missing";
              const registered = app.router.modules.map((m) => m.definition.identifier).sort();
              const pending = [...document.querySelectorAll("[data-controller]")].flatMap((el) => el.dataset.controller.split(/\s+/).filter(Boolean).filter((id) => !app.getControllerForElementAndIdentifier(el, id)));
              return { registered, notConnected: [...new Set(pending)], turbo: typeof window.Turbo };
            } catch (e) {
              return "stimulus probe failed: " + String(e && e.message || e).slice(0, 200);
            }
          })(),
          inputLog: window.__inputLog || "not installed",
          lifecycle: window.__lifecycle || "not installed"
        });
      })()
    JS
    "#{json}\nDocument now: #{doc_state}\nClick trace: #{(@click_trace || []).to_json}"
  rescue => e
    "diagnostics unavailable: #{e.class}: #{e.message}"
  end

  # Click through the Turbo/Stimulus settle race behind the lost-input
  # flakes: between finding a node and Chrome dispatching the click, a
  # re-render can detach it (CDP "Node with given id does not belong to the
  # document") or an open animation can move its coordinates, so the events
  # land nowhere and the page never logs them. The wait only proceeds on a
  # stable bounding rect across two animation frames, and the retry fires
  # only on a stale-node error, re-finding the same control and clicking the
  # live node once. Any other error raises unchanged: a control that never
  # settles or a real regression still fails the test.
  def settled_click_button(locator, name: locator, **options) = settled_click(:button, locator, name: name, **options)
  # Navigation links only. A link click has an observable outcome: the page
  # body is replaced (Turbo) or a full load happens, or the URL changes. When
  # neither happens within CLICK_EFFECT_WAIT the click was lost and is retried
  # once on a re-found node; if the retry also has no effect the click itself
  # raises, so a link that never navigates fails here and not at a later
  # assertion. A link with no href or href="#" is rejected: it has no
  # navigation to observe, so use settled_click_button or a plain click.
  # Tradeoff: a link slower than the wait would be clicked twice, which for a
  # navigation link lands on the same page. Buttons are not verified this way
  # because a second click could resubmit a form.
  CLICK_EFFECT_WAIT = 2.0

  def settled_click_link(locator, name: locator, **options)
    assert_navigation_link!(locator, **options)
    mark_document_for_click_effect
    settled_click(:link, locator, name: name, **options)
    return if click_took_effect?

    # Lost-click evidence: logged even when the retry works, so a passing run
    # still leaves the data (control geometry, what sits at its center, viewport,
    # focus, and the page's own input log) for the first lost click.
    warn_lost_click(name, "first attempt")
    settled_click(:link, locator, name: "#{name} (retry: first click had no effect)", **options)
    return if click_took_effect?

    warn_lost_click(name, "after retry")
    raise "link click had no effect after retry: #{name}\nClick trace: #{(@click_trace || []).to_json}"
  end

  # One CLICK_LOST line per lost click: what the page logged for input after the
  # click was dispatched. Never raises and never clicks.
  def warn_lost_click(name, stage)
    warn "CLICK_LOST test=#{self.class}##{self.name} stage=#{stage} control=#{name} trace=#{(@click_trace || []).last(2).to_json} diagnostics=#{input_diagnostics(name)}"
  rescue => e
    warn "CLICK_LOST unavailable: #{e.class}"
  end

  # Buttons, only when the click has an outcome the test can observe. Without a
  # block the outcome is a navigation or Turbo body swap (a submit or a link-like
  # button), checked like a link click. With a block the outcome is whatever the
  # block returns (for example a dialog closing). The click is repeated only
  # when that outcome has NOT happened within CLICK_EFFECT_WAIT, so a submit that
  # already went through is never sent twice; if the retry also has no effect the
  # click raises. A button with no observable outcome keeps settled_click_button.
  def settled_click_button_until(locator, name: locator, **options, &effect)
    mark_document_for_click_effect unless effect
    settled_click(:button, locator, name: name, **options)
    return if click_took_effect?(&effect)

    warn_lost_click(name, "first attempt")
    settled_click(:button, locator, name: "#{name} (retry: first click had no effect)", **options)
    return if click_took_effect?(&effect)

    warn_lost_click(name, "after retry")
    raise "button click had no effect after retry: #{name}\nClick trace: #{(@click_trace || []).to_json}"
  end

  def assert_navigation_link!(locator, **options)
    href = find(:link, locator, **options).evaluate_script("this.getAttribute('href')")
    raise ArgumentError, "settled_click_link is for navigation links; #{locator.inspect} has href #{href.inspect}" if href.blank? || href == "#"
  end

  # A marker on <body> goes away with a Turbo body swap and with a full load,
  # so its absence (or a changed URL) is the observable effect of a link click.
  # The marker is set once, before the first click: a body swap or URL change
  # stays visible to the check after the retry too.
  def mark_document_for_click_effect
    page.execute_script("document.body.setAttribute('data-click-mark', location.href)")
  end

  # A driver error while checking counts as no effect, so the retry or the
  # raise runs; the poll keeps trying until the deadline.
  def click_took_effect?(&effect)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + CLICK_EFFECT_WAIT
    loop do
      begin
        return true if effect ? effect.call : page.evaluate_script("document.body.getAttribute('data-click-mark') !== location.href")
      rescue Selenium::WebDriver::Error::WebDriverError
        nil
      end
      return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

      sleep 0.05
    end
  end

  def settled_click(kind, locator, name: locator, **options)
    node = find(kind, locator, **options)
    wait_for_stable_rect(node)
    diag_click(node, name)
  rescue Selenium::WebDriver::Error::StaleElementReferenceError, Selenium::WebDriver::Error::UnknownError => e
    raise if e.is_a?(Selenium::WebDriver::Error::UnknownError) && !e.message.include?("does not belong to the document")

    node = find(kind, locator, **options)
    wait_for_stable_rect(node)
    diag_click(node, "#{name} (retry after stale node)")
  end

  # Resolves once the control's bounding rect is unchanged across two
  # animation frames (or after one unstable pair), so an opening dialog or
  # details animation cannot move the click target mid-dispatch.
  def wait_for_stable_rect(node)
    page.evaluate_async_script(<<~JS, node)
      const el = arguments[0], done = arguments[arguments.length - 1];
      const rect = () => { const r = el.getBoundingClientRect(); return [r.x, r.y, r.width, r.height].join(","); };
      const a = rect();
      requestAnimationFrame(() => {
        const b = rect();
        if (a === b) return done(true);
        requestAnimationFrame(() => done(rect() === b));
      });
    JS
  end

  # Re-raises an expectation failure with the diagnostics appended.
  def with_input_diagnostics(*labels)
    yield
  rescue Minitest::Assertion, Capybara::ExpectationNotMet => e
    raise e.class, "#{e.message}\nInput diagnostics: #{input_diagnostics(*labels)}", e.backtrace
  end

  # Page-side action log for failure diagnosis. Registered once per browser
  # session through CDP (see register_input_capture) so it exists from the start
  # of every document, and also usable through install_input_log. Rules:
  # - idempotent per document, top frame only, never throws into the page;
  # - listeners only (capture, passive): no wrapped fetch/XHR, no DOM writes;
  # - records event type, tag, input type, disabled flag and an allowlisted id.
  #   It never records input values, printable key names, element text, URLs or
  #   hosts. Non-printable keys are named from a fixed list; the rest is "char".
  # - ring buffers of at most 200 entries (120 chars each) with a dropped count.
  INPUT_LOG_JS = <<~'JS'
    (function () {
      try {
        if (window !== window.top || window.__inputLogInstalled) return;
        window.__inputLogInstalled = true;
        var MAX = 200, MAXLEN = 120;
        var now = function () { return Math.round(performance.now()); };
        window.__docId = Math.random().toString(36).slice(2, 8);
        window.__inputInstalledAt = now();
        window.__inputLog = []; window.__inputLogDropped = 0;
        window.__lifecycle = []; window.__lifecycleDropped = 0;
        var push = function (list, dropped, text) {
          if (window[list].length >= MAX) { window[list].shift(); window[dropped]++; }
          window[list].push((now() + "ms " + text).slice(0, MAXLEN));
        };
        var KEYS = { Enter: 1, Escape: 1, Tab: 1, Backspace: 1, Delete: 1, ArrowUp: 1, ArrowDown: 1, ArrowLeft: 1, ArrowRight: 1, Home: 1, End: 1, PageUp: 1, PageDown: 1, Shift: 1, Control: 1, Alt: 1, Meta: 1 };
        var TYPES = { text: 1, number: 1, email: 1, password: 1, checkbox: 1, radio: 1, submit: 1, button: 1, date: 1, search: 1, hidden: 1, tel: 1, url: 1 };
        var IDS = /^(transaction_(outflow|inflow|payee|memo|date|category_id)|split_(outflow|inflow)|split_rows_[0-9]{1,2}_(outflow|inflow|memo|category_id)|reconcile_balance|target_amount|account_name|wz-name|wz-bal|dlg-(basic|basic-t|editor|editor-t|err-t|error|fresh-start|fresh-t|mig-t|migrate|reconciled-delete|reconciled-delete-t|reconciled-save|reconciled-save-t|warn|warn-t|wiz-t|wizard))$/;
        var token = function (el) {
          if (!el || !el.tagName) return el && el.nodeType === 9 ? "#document" : "none";
          var out = String(el.tagName).toLowerCase().replace(/[^a-z0-9]/g, "").slice(0, 12);
          if (el.tagName === "INPUT") out += ":" + (TYPES[el.type] ? el.type : "other");
          if (el.id) out += IDS.test(el.id) ? "#" + el.id : "#?";
          if (el.disabled === true) out += " disabled";
          return out;
        };
        window.__inputLogToken = token;
        window.__inputLogMark = function (label) { if (label === "manual install") push("__inputLog", "__inputLogDropped", "mark " + label); };
        var act = function (type, extra) { document.addEventListener(type, function (e) { try { push("__inputLog", "__inputLogDropped", type + (extra ? extra(e) : "") + " " + token(e.target)); } catch (x) { window.__inputLogError = x.name; } }, { capture: true, passive: true }); };
        var keyInfo = function (e) {
          var k = KEYS[e.key] ? e.key : (typeof e.key === "string" && e.key.length === 1 ? "char" : "key?");
          return " " + k + (e.ctrlKey ? "+ctrl" : "") + (e.metaKey ? "+meta" : "") + (e.altKey ? "+alt" : "");
        };
        ["keydown", "keyup"].forEach(function (t) { act(t, keyInfo); });
        ["beforeinput", "input"].forEach(function (t) { act(t, function (e) { return " " + String(e.inputType || "").replace(/[^A-Za-z]/g, "").slice(0, 30); }); });
        ["pointerdown", "mousedown", "mouseup", "click"].forEach(function (t) { act(t); });
        act("toggle", function (e) { return " open=" + (e.target && e.target.open === true); });
        ["turbo:click", "turbo:before-fetch-request", "turbo:before-fetch-response", "turbo:visit", "turbo:submit-start", "turbo:submit-end", "turbo:frame-load"].forEach(function (t) { act(t); });
        var life = function (target, type) { target.addEventListener(type, function () { try { push("__lifecycle", "__lifecycleDropped", type + " " + document.visibilityState + "/" + document.readyState); } catch (x) { window.__inputLogError = x.name; } }, { capture: true, passive: true }); };
        ["pagehide", "pageshow", "beforeunload"].forEach(function (t) { life(window, t); });
        ["visibilitychange", "readystatechange", "DOMContentLoaded", "turbo:before-visit", "turbo:before-render", "turbo:render", "turbo:load"].forEach(function (t) { life(document, t); });
        if (window.navigation) window.navigation.addEventListener("navigate", function (e) { try { push("__lifecycle", "__lifecycleDropped", "navigate " + String(e.navigationType).replace(/[^a-z]/g, "").slice(0, 10)); } catch (x) { window.__inputLogError = x.name; } }, { capture: true, passive: true });
      } catch (e) {
        try { window.__inputLogError = e && e.name; } catch (x) {}
      }
    })();
  JS
end

# Guard comment: keeps the web editor from re-indenting the final line on bulk fill.
