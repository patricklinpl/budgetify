# Test harness only. Asks Chrome, through CDP, to report the page as focused
# (Emulation.setFocusEmulationEnabled) so document.hasFocus() does not depend on
# the real window focus of a headless CI session. [engineering]
#
# Why: CI system tests failed with FocusBeforeKeys::PageNotFocused (document.hasFocus()
# false for 2s, active element the field to type in) in different tests on
# different runs. Real window focus in headless Chrome on a CI runner is not
# something the tests can rely on; emulated focus removes that dependency.
#
# Scope: one CDP call per activate_page, made from test setup (so once per test,
# not once per browser session) and never per gesture. It does not click, type,
# retry or wait. A failure never fails the test; the caller gets false and warns
# once. It changes what the tests exercise: the page is always focused, so a
# focus-loss bug in the app itself would not show up here.
module FocusEmulation
  COMMAND = "Emulation.setFocusEmulationEnabled".freeze

  module_function

  # Returns true when the command was accepted, false when the browser refused
  # or could not be reached.
  def enable(browser)
    browser.execute_cdp(COMMAND, enabled: true)
    true
  rescue StandardError
    false
  end
end
