require "application_system_test_case"

class AccountOpeningSystemTest < ApplicationSystemTestCase
  # #55 ACCT-01 [reference T]: creating an unlinked Checking with a 1000
  # balance writes exactly one opening transaction, and the sidebar, the
  # register and Ready to Assign all agree on 1000.
  test "creating a checking account records one opening row everywhere" do
    travel_to Time.zone.local(2026, 12, 15, 12) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Account opening audit")

      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path

      visit users_budget_path(plan.public_id)
      click_link "Add account"
      fill_in "Account nickname", with: "Everyday Checking"
      select "Checking", from: "Account type"
      fill_in "Current balance", with: "1000"
      click_button "Add account"

      assert_text "Account added."
      account = Account.not_deleted.find_by!(budget_id: plan.id, name: "Everyday Checking")
      assert_equal 1, account.transactions.not_deleted.count
      opening = account.transactions.not_deleted.sole
      assert_predicate opening, :opening_balance?
      assert_equal 1_000_000, opening.amount

      within(".app-shell-account", text: "Everyday Checking") do
        assert_selector ".app-shell-account-name", exact_text: "Everyday Checking"
        assert_text "$1,000.00"
      end
      within(".shell-balance-summary") do
        assert_text "Cleared $1,000.00"
        assert_text "Uncleared $0.00"
        assert_text "Working $1,000.00"
      end
      visit users_budget_path(plan.public_id)
      assert_selector ".shell-pill-amount", exact_text: "$1,000.00"
      assert_selector ".shell-pill-label", exact_text: "Ready to Assign"

      visit users_budget_account_transactions_path(plan.public_id, account.public_id)
      assert_selector "input[name='transaction_ids[]']", count: 1
      assert_selector "td[data-label=Payee]", exact_text: "Starting Balance"
      assert_selector "td[data-label=Inflow]", exact_text: "$1,000.00"
    end
  end
end
