require "application_system_test_case"

class AccountDeleteTrackingSystemTest < ApplicationSystemTestCase
  # #55 TRACK-03 [reference T/O]: delete with additional history is disabled
  # and says why; a new tracking Liability at -50 with only its opening
  # balance offers Delete Account and removes the account and the opening row
  # at once, with other balances unchanged after a reload. Deleting an
  # account with additional activity is not established by this case.
  test "delete is disabled with history and immediate for an opening-only liability" do
    travel_to Time.zone.local(2026, 12, 15, 12) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Delete audit")
      Account.open!(budget: plan, attributes: { "name" => "Everyday Checking", "type" => "checking", "balance" => 1_000_000 })
      house = Account.open!(budget: plan, attributes: { "name" => "House", "type" => "otherAsset", "balance" => 500_000 })
      house.adjust_balance!(450_000)

      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path

      visit edit_users_budget_account_path(plan.public_id, house.public_id)
      assert_text "Delete is unavailable because this account has other transactions, transfers or scheduled items. Remove those first."
      assert_button "Delete account", disabled: true

      visit users_budget_path(plan.public_id)
      click_link "Add account"
      fill_in "Account nickname", with: "Card Debt"
      select "Liability (tracking)", from: "Account type"
      fill_in "Current balance", with: "-50"
      click_button "Add account"
      assert_text "Account added."

      liability = Account.not_deleted.find_by!(budget_id: plan.id, name: "Card Debt")
      assert_equal(-50_000, liability.balance)
      within(".app-shell-account-group", text: "TRACKING") do
        within(".app-shell-account", text: "Card Debt") { assert_text "-$50.00" }
      end

      visit edit_users_budget_account_path(plan.public_id, liability.public_id)
      assert_text "This account only has its starting balance. Deleting it removes the account and that row right away."
      click_button "Delete account"
      assert_text "Account deleted."
      assert_predicate liability.reload, :deleted?
      assert liability.transactions.not_deleted.empty?
      assert_no_selector ".app-shell-account", text: "Card Debt"

      visit users_budget_path(plan.public_id)
      assert_no_selector ".app-shell-account", text: "Card Debt"
      within(".app-shell-account-group", text: "CASH") do
        assert_selector ".app-shell-account-group-header", text: "$1,000.00"
      end
      within(".app-shell-account-group", text: "TRACKING") do
        within(".app-shell-account", text: "House") { assert_text "$450.00" }
      end
      assert_selector ".shell-pill-amount", exact_text: "$1,000.00"
    end
  end
end
