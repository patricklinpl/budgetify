require "application_system_test_case"

# #306: the password manager's leak check opened a "Change your password" dialog
# after the form login and the page stopped receiving input. Reads the profile
# of the running browser, so it checks the prefs Chrome actually got, not only
# the constant.
class ChromePasswordManagerOffTest < ApplicationSystemTestCase
  test "the browser profile has the password manager and its leak check turned off" do
    visit users_sign_in_path
    profile_dir = page.driver.browser.capabilities["chrome"].fetch("userDataDir")
    prefs = JSON.parse(File.read(File.join(profile_dir, "Default", "Preferences")))

    assert_equal false, prefs.dig("profile", "password_manager_leak_detection")
    assert_equal false, prefs.dig("profile", "password_manager_enabled")
    assert_equal false, prefs["credentials_enable_service"]
  end
end
