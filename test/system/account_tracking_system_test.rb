require "application_system_test_case"

class AccountTrackingSystemTest < ApplicationSystemTestCase
  # #55 TRACK-01 [reference T]: a tracking Asset at 500 sits in TRACKING, not
  # spendable cash. Changing today's balance to 450 writes an auditable 50
  # Manual Balance Adjustment outflow instead of rewriting history, leaving
  # the opening row intact.
  test "a tracking asset adjusts to a new balance with an auditable outflow" do
    travel_to Time.zone.local(2026, 12, 15, 12) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Tracking audit")
      Account.open!(budget: plan, attributes: { "name" => "Everyday Checking", "type" => "checking", "balance" => 1_000_000 })

      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path

      visit users_budget_path(plan.public_id)
      click_link "Add account"
      fill_in "Account nickname", with: "House"
      select "Asset (tracking)", from: "Account type"
      fill_in "Current balance", with: "500"
      click_button "Add account"
      assert_text "Account added."

      account = Account.not_deleted.find_by!(budget_id: plan.id, name: "House")
      assert_equal 500_000, account.balance
      assert_not account.on_budget?
      within(".app-shell-account-group", text: "TRACKING") do
        within(".app-shell-account", text: "House") { assert_text "$500.00" }
      end
      within(".app-shell-account-group", text: "CASH") do
        assert_selector ".app-shell-account-group-header", text: "$1,000.00"
        assert_no_selector ".app-shell-account", text: "House"
      end

      visit users_budget_path(plan.public_id)
      assert_selector ".shell-pill-amount", exact_text: "$1,000.00"

      visit edit_users_budget_account_path(plan.public_id, account.public_id)
      fill_in "adjustment_balance", with: "450"
      click_button "Adjust balance"
      assert_text "Balance adjusted."

      assert_equal 450_000, account.reload.balance
      adjustment = account.transactions.not_deleted.find_by!(opening_balance: [ false, nil ])
      assert_equal(-50_000, adjustment.amount)
      assert_equal "Manual Balance Adjustment", adjustment.payee.name
      assert_equal 2, account.transactions.not_deleted.count

      within(".app-shell-account-group", text: "TRACKING") do
        within(".app-shell-account", text: "House") { assert_text "$450.00" }
      end

      visit users_budget_account_transactions_path(plan.public_id, account.public_id)
      assert_selector "input[name='transaction_ids[]']", count: 2
      assert_selector "td[data-label=Payee]", exact_text: "Starting Balance"
      within("tr", text: "Manual Balance Adjustment") do
        assert_selector "td[data-label=Outflow]", exact_text: "$50.00"
      end
      visit users_budget_path(plan.public_id)
      assert_selector ".shell-pill-amount", exact_text: "$1,000.00"
    end
  end
end
