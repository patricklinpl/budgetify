require "application_system_test_case"

class AccountSavingsSystemTest < ApplicationSystemTestCase
  # #55 ACCT-04 [reference T]: a Savings account created with 100 shows 100
  # cleared, 0 uncleared and 100 working in its register, and it contributes
  # to the sidebar's Cash group total.
  test "a savings account shows its balance summary and joins the Cash group" do
    travel_to Time.zone.local(2026, 12, 15, 12) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Savings audit")
      Account.open!(budget: plan, attributes: { "name" => "Everyday Checking", "type" => "checking", "balance" => 1_000_000 })

      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path

      visit users_budget_path(plan.public_id)
      click_link "Add account"
      fill_in "Account nickname", with: "Rainy Day"
      select "Savings", from: "Account type"
      fill_in "Current balance", with: "100"
      click_button "Add account"
      assert_text "Account added."

      account = Account.not_deleted.find_by!(budget_id: plan.id, name: "Rainy Day")
      assert_equal 100_000, account.balance
      assert_equal 100_000, account.cleared_balance
      assert_equal 0, account.uncleared_balance

      within(".shell-balance-summary") do
        assert_text "Cleared $100.00"
        assert_text "Uncleared $0.00"
        assert_text "Working $100.00"
      end
      within(".app-shell-account-group", text: "CASH") do
        assert_selector ".app-shell-account-group-header", text: "$1,100.00"
        within(".app-shell-account", text: "Rainy Day") { assert_text "$100.00" }
        within(".app-shell-account", text: "Everyday Checking") { assert_text "$1,000.00" }
      end

      visit users_budget_account_transactions_path(plan.public_id, account.public_id)
      assert_selector "input[name='transaction_ids[]']", count: 1
      assert_selector "td[data-label=Payee]", exact_text: "Starting Balance"
      assert_selector "td[data-label=Inflow]", exact_text: "$100.00"
    end
  end
end
