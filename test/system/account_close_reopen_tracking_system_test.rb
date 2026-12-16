require "application_system_test_case"

class AccountCloseReopenTrackingSystemTest < ApplicationSystemTestCase
  # #55 TRACK-02 [reference T]: closing a tracking account at 450 writes the
  # required zeroing adjustment and keeps history; reopening returns 0, not
  # 450; closing and reopening at 0 adds no further zeroing amount.
  test "closing a tracking account zeroes it audibly and reopening returns zero" do
    travel_to Time.zone.local(2026, 12, 15, 12) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Close audit")
      account = Account.open!(budget: plan, attributes: { "name" => "House", "type" => "otherAsset", "balance" => 450_000 })

      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path

      visit edit_users_budget_account_path(plan.public_id, account.public_id)
      click_button "Close account"
      within "dialog#dlg-close-account[open]" do
        assert_text "Before you can close this account, the balance will have to be zeroed out. An adjustment transaction will be created for -$450.00."
        assert_no_text "The money in this account will be removed from your plan."
        click_button "Cancel"
      end
      assert_no_selector "dialog#dlg-close-account[open]"
      assert_not account.reload.closed?
      assert_equal 1, account.transactions.not_deleted.count

      click_button "Close account"
      within("dialog#dlg-close-account[open]") { click_button "Adjust Balance & Close" }
      assert_text "Account closed."

      assert_predicate account.reload, :closed?
      assert_equal 0, account.balance
      zeroing = account.transactions.not_deleted.find_by!(opening_balance: [ false, nil ])
      assert_equal(-450_000, zeroing.amount)
      assert_equal "Manual Balance Adjustment", zeroing.payee.name
      assert_equal 2, account.transactions.not_deleted.count

      within(".app-shell-account-group--closed") do
        assert_selector ".app-shell-account-name", exact_text: "House"
      end
      assert_no_selector ".app-shell-account-group", text: "TRACKING"

      visit users_budget_account_transactions_path(plan.public_id, account.public_id)
      assert_selector "input[name='transaction_ids[]']", count: 2
      assert_selector "td[data-label=Payee]", exact_text: "Starting Balance"
      within("tr", text: "Manual Balance Adjustment") do
        assert_selector "td[data-label=Outflow]", exact_text: "$450.00"
      end

      visit edit_users_budget_account_path(plan.public_id, account.public_id)
      click_button "Reopen account"
      assert_text "Account reopened at zero."
      assert_not account.reload.closed?
      assert_equal 0, account.balance
      assert_equal 2, account.transactions.not_deleted.count
      within(".app-shell-account-group", text: "TRACKING") do
        within(".app-shell-account", text: "House") { assert_text "$0.00" }
      end

      visit edit_users_budget_account_path(plan.public_id, account.public_id)
      assert_text "History is kept."
      click_button "Close account"
      assert_text "Account closed."
      assert_equal 2, account.transactions.not_deleted.count

      visit edit_users_budget_account_path(plan.public_id, account.public_id)
      click_button "Reopen account"
      assert_text "Account reopened at zero."
      assert_equal 0, account.reload.balance
      assert_equal 2, account.transactions.not_deleted.count
    end
  end
end
