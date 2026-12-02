require "test_helper"
require_relative "input_delivery_detector"

# Unit tests for InputDeliveryDetector with a fake browser; no real Chrome.
class InputDeliveryDetectorTest < ActiveSupport::TestCase
  class FakeBrowser
    attr_accessor :doc_id, :deliver_after, :matched, :broken

    def initialize(doc_id: "abc123")
      @doc_id = doc_id
      @matched = 1
      @deliver_after = 0
      @polls = 0
    end

    def execute_cdp(*) = {}

    def execute_script(script)
      raise "page wedged" if @broken && script.include?("var types")
      return JSON.generate({ installed: true, total: 5, docId: "abc123" }) if script.include?("total: window")

      @polls += 1
      JSON.generate({ installed: true, docId: @doc_id, matched: @polls > @deliver_after ? @matched : 0, fresh: 2, docAgeMs: 900 })
    end
  end

  FakeElement = Struct.new(:tag, :type) do
    def tag_name = tag
    def attribute(_name) = type
  end

  setup do
    InputDeliveryDetector.reset
    @now = 10.0
    @clock = -> { @now }
    @sleeper = ->(s) { @now += s }
    @rows = []
    @lines = []
    @recorder = ->(row) { @rows << row }
    @warner = ->(line) { @lines << line }
    @element = FakeElement.new("input", "text")
    @browser = FakeBrowser.new
    InputReadinessGate.disarm
    InputReadinessGate.arm(@browser, clock: @clock)
  end

  teardown { InputReadinessGate.disarm }

  def watch(kind: :send_keys, count: 1, types: InputDeliveryDetector::KEY_TYPES, element: @element, &block)
    InputDeliveryDetector.watch(element, kind, count, types, clock: @clock, sleeper: @sleeper,
                                recorder: @recorder, warner: @warner, &(block || -> { :done }))
  end

  test "delivered input passes quietly, returns the command result and records a row" do
    assert_equal :done, watch
    assert_empty @lines
    assert_equal 1, @rows.size
    assert_equal true, @rows.first[:ok]
    assert_equal "delivered", @rows.first[:outcome]
    assert_equal 1, @rows.first[:index]
  end

  test "input that arrives inside the budget passes" do
    @browser.deliver_after = 3
    watch
    assert_equal true, @rows.first[:ok]
  end

  test "undelivered keys raise NotReady with context and log INPUT_CHECK" do
    @browser.deliver_after = 10_000
    error = assert_raises(InputReadinessGate::NotReady) { watch(count: 3) }
    assert_match(/input not delivered: send_keys/, error.message)
    assert_match(/expected >=1 of keydown for 3 input/, error.message)
    assert_match(/input #1, doc abc123/, error.message)
    assert_match(/doc age 0\.9s/, error.message)
    assert_match(/INPUT_CHECK outcome=lost/, @lines.join)
    assert_equal false, @rows.first[:ok]
    assert_equal "lost", @rows.first[:outcome]
  end

  test "the failed check gives up at the budget, not later" do
    @browser.deliver_after = 10_000
    assert_raises(InputReadinessGate::NotReady) { watch }
    assert_operator @rows.first[:latency_ms], :<=, 260
  end

  test "a document swap during the window is telemetry only: recorded as doc_changed, never raises" do
    @browser.doc_id = "zzz999"
    assert_equal :done, watch(kind: :click, types: InputDeliveryDetector::CLICK_TYPES)
    assert_equal "doc_changed", @rows.first[:outcome]
    assert_equal true, @rows.first[:doc_changed]
    assert_empty @lines
  end

  test "an unreadable page gives no verdict" do
    @browser.broken = true
    assert_equal :done, watch
    assert_empty @rows
  end

  test "file inputs and option clicks are exempt" do
    @browser.deliver_after = 10_000
    assert_equal :done, watch(element: FakeElement.new("input", "file"))
    assert_equal :done, watch(kind: :click, types: InputDeliveryDetector::CLICK_TYPES, element: FakeElement.new("option", nil))
  end

  test "no armed browser means the command just runs" do
    InputReadinessGate.disarm
    assert_equal :done, watch
    assert_empty @rows
  end

  test "key_count counts chars and symbols, including chords" do
    assert_equal 5, InputDeliveryDetector.key_count([ "ab", :enter, [ :shift, "c" ] ])
  end

  test "install prepends Hook once" do
    InputDeliveryDetector.install
    InputDeliveryDetector.install
    assert_equal 1, Selenium::WebDriver::Element.ancestors.count(InputDeliveryDetector::Hook)
  end
end

# Guard comment: keeps the web editor from re-indenting the final line on bulk fill.
