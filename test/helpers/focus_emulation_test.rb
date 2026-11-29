require "test_helper"
require_relative "../test_helpers/focus_emulation"

# No browser: pins the single CDP call the harness makes and that a refusal never raises.
class FocusEmulationTest < ActiveSupport::TestCase
  class FakeBrowser
    attr_reader :calls

    def initialize(error: nil)
      @calls = []
      @error = error
    end

    def execute_cdp(command, params = {})
      @calls << [ command, params ]
      raise @error if @error

      {}
    end
  end

  test "enabling sends Emulation.setFocusEmulationEnabled with enabled true, once" do
    browser = FakeBrowser.new
    assert FocusEmulation.enable(browser)
    assert_equal [ [ "Emulation.setFocusEmulationEnabled", { enabled: true } ] ], browser.calls
  end

  test "a browser that refuses the command returns false and does not raise" do
    browser = FakeBrowser.new(error: RuntimeError.new("unknown command"))
    assert_not FocusEmulation.enable(browser)
    assert_equal 1, browser.calls.size
  end
end
