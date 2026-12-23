require "application_system_test_case"

class UserTimeZoneSystemTest < ApplicationSystemTestCase
  test "first login adopts the browser zone, and saving another zone changes the default date" do
    user = users(:one)
    user.update!(time_zone: nil)
    plan = PlanLifecycle.create_plan(user, name: "Local calendar")
    account = plan.accounts.create!(name: "Bank", type: "checking")
    travel_to Time.utc(2027, 1, 1, 3) do
      visit users_sign_in_path
      browser_zone = page.evaluate_script("Intl.DateTimeFormat().resolvedOptions().timeZone")
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit users_budgets_path
      assert_select "Account time zone", selected: browser_zone
      assert_equal browser_zone, user.reload.time_zone

      { "America/Los_Angeles" => "2026-12-31", "Asia/Tokyo" => "2027-01-01" }.each do |zone, date|
        visit users_budgets_path
        select zone, from: "Account time zone"
        click_button "Save time zone"
        assert_text "Time zone saved for all your plans."
        visit users_budgets_path
        assert_select "Account time zone", selected: zone
        visit new_users_budget_account_transaction_path(plan.public_id, account.public_id)
        assert_field "transaction_date", with: date
      end
    end
  end
end
