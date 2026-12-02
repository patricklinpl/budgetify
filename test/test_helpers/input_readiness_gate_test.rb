require "test_helper"
require_relative "input_readiness_gate"

# Unit tests for InputReadinessGate with a fake browser; no real Chrome.
class InputReadinessGateTest < ActiveSupport::TestCase
  class FakeBrowser
    attr_reader :dispatched

    def initialize(installed: true, doc_id: "abc123", deliver_after: 0)
      @installed = installed
      @doc_id = doc_id
      @deliver_after = deliver_after
      @polls = 0
      @dispatched = []
    end

    def execute_cdp(command, **params)
      @dispatched << [ command, params ]
      {}
    end

    def execute_script(script)
      if script.include?("installed")
        return "not json" if @raise_pre
        return JSON.generate({ installed: false }) unless @installed

        JSON.generate({ installed: true, len: 3, docId: @doc_id, docAgeMs: 450 })
      else
        @polls += 1
        @polls > @deliver_after
      end
    end

    def raise_pre!
      @raise_pre = true
    end
  end

  setup do
    InputReadinessGate.disarm
    @lines = []
    @records = []
    @warner = ->(line) { @lines << line }
    @recorder = ->(fields) { @records << fields }
    @now = 100.0
    @clock = -> { @now }
    @sleeper = ->(seconds) { @now += seconds }
  end

  teardown { InputReadinessGate.disarm }

  def ensure_ready(browser)
    InputReadinessGate.ensure_ready(warner: @warner, clock: @clock, sleeper: @sleeper, recorder: @recorder)
  end

  test "young session: probe dispatches Shift, passes when the listener sees it, logs and records" do
    browser = FakeBrowser.new(deliver_after: 1)
    InputReadinessGate.arm(browser, clock: @clock)

    ensure_ready(browser)

    assert_equal 2, browser.dispatched.size
    assert_equal({ type: "rawKeyDown", windowsVirtualKeyCode: 16, key: "Shift", code: "ShiftLeft" }, browser.dispatched.first[1])
    assert_equal "Input.dispatchKeyEvent", browser.dispatched.first[0]
    line = @lines.find { |l| l.include?("GATE_PROBE") }
    assert_match(/outcome=pass/, line)
    assert_match(/session_age_s=0\.00/, line)
    assert_match(/doc_age_s=0\.45/, line)
    assert_match(/latency_ms=\d+/, line)
    assert_equal 1, @records.size
    assert_equal true, @records.first[:ok]
  end

  test "passed document is not probed again, a new document is" do
    browser = FakeBrowser.new
    InputReadinessGate.arm(browser, clock: @clock)

    ensure_ready(browser)
    ensure_ready(browser)
    assert_equal 2, browser.dispatched.size

    other = FakeBrowser.new(doc_id: "def456")
    InputReadinessGate.disarm
    InputReadinessGate.arm(other, clock: @clock)
    ensure_ready(other)
    assert_equal 2, other.dispatched.size
  end

  test "undelivered probe raises NotReady naming the pipeline, logs outcome=fail" do
    browser = FakeBrowser.new(deliver_after: 10_000)
    InputReadinessGate.arm(browser, clock: @clock)

    error = assert_raises(InputReadinessGate::NotReady) { ensure_ready(browser) }
    assert_match(/session input pipeline not ready/, error.message)
    assert_match(/outcome=fail/, @lines.join("\n"))
    assert_equal false, @records.first[:ok]
  end

  test "session older than the window is not probed" do
    browser = FakeBrowser.new
    InputReadinessGate.arm(browser, clock: @clock)
    @now += InputReadinessGate::SESSION_WINDOW + 1

    ensure_ready(browser)

    assert_empty browser.dispatched
    assert_empty @lines
  end

  test "missing capture listener warns no-capture and does not raise" do
    browser = FakeBrowser.new(installed: false)
    InputReadinessGate.arm(browser, clock: @clock)

    ensure_ready(browser)

    assert_match(/outcome=no-capture/, @lines.join("\n"))
    assert_empty browser.dispatched
  end

  test "a wedged page read warns outcome=error and does not raise" do
    browser = FakeBrowser.new
    browser.raise_pre!
    InputReadinessGate.arm(browser, clock: @clock)

    ensure_ready(browser)

    assert_match(/outcome=error/, @lines.join("\n"))
  end

  test "arm ignores browsers without CDP" do
    InputReadinessGate.arm(Object.new, clock: @clock)
    InputReadinessGate.ensure_ready(warner: @warner, clock: @clock, sleeper: @sleeper)
    assert_empty @lines
  end

  test "install prepends GateHook once" do
    InputReadinessGate.install
    InputReadinessGate.install
    assert_equal 1, Selenium::WebDriver::Element.ancestors.count(InputReadinessGate::GateHook)
  end
end
