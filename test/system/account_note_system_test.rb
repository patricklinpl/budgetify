require "application_system_test_case"

class AccountNoteSystemTest < ApplicationSystemTestCase
  # #55 ACCT-03 [reference T]: a saved account note is still there when the
  # account's edit UI is reopened. Name, cancel and isolation cases are P in
  # the audit and stay out of this slice.
  test "a saved note is shown when the account edit page is reopened" do
    travel_to Time.zone.local(2026, 12, 15, 12) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Account note audit")
      account = Account.open!(budget: plan, attributes: { "name" => "Everyday Checking", "type" => "checking", "balance" => 1_000_000 })

      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path

      visit edit_users_budget_account_path(plan.public_id, account.public_id)
      fill_in "Note", with: "Renewal reminder"
      click_button "Save account"
      assert_text "Account saved."
      assert_equal "Renewal reminder", account.reload.note
      assert_equal "Everyday Checking", account.name

      visit users_budget_path(plan.public_id)
      visit edit_users_budget_account_path(plan.public_id, account.public_id)
      assert_field "Note", with: "Renewal reminder"
      assert_field "Account nickname", with: "Everyday Checking"
    end
  end
end
