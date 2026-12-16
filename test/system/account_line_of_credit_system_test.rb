require "application_system_test_case"

class AccountLineOfCreditSystemTest < ApplicationSystemTestCase
  # #55 ACCT-LOC-01 [reference T]: an unlinked Line of Credit at -100 sits
  # under CREDIT with cleared/working -100 and uncleared 0, gets a zero
  # payment category, leaves the Cash group and Ready to Assign alone, and an
  # opening-only Delete removes the account and its paired category while
  # existing cards stay. Loan-like interest/payment behavior is U. The
  # register's payment affordance is the transfer payee ("record a transfer
  # or card payment"), not a separate Payment button [engineering].
  test "a line of credit lands under credit and deletes opening-only" do
    travel_to Time.zone.local(2026, 12, 15, 12) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Line of credit audit")
      Account.open!(budget: plan, attributes: { "name" => "Everyday Checking", "type" => "checking", "balance" => 1_000_000 })
      visa = Account.open!(budget: plan, attributes: { "name" => "Visa", "type" => "creditCard", "balance" => 0 })

      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path

      visit users_budget_path(plan.public_id)
      click_link "Add account"
      fill_in "Account nickname", with: "Loc"
      select "Line of Credit", from: "Account type"
      fill_in "Current balance", with: "-100"
      click_button "Add account"
      assert_text "Account added."

      account = Account.not_deleted.find_by!(budget_id: plan.id, name: "Loc")
      assert_equal(-100_000, account.balance)
      assert account.payment_category.present?

      within(".shell-balance-summary") do
        assert_text "Cleared -$100.00"
        assert_text "Uncleared $0.00"
        assert_text "Working -$100.00"
      end
      within(".app-shell-account-group", text: "CREDIT") do
        within(".app-shell-account", text: "Loc") { assert_text "-$100.00" }
      end
      within(".app-shell-account-group", text: "CASH") do
        assert_selector ".app-shell-account-group-header", text: "$1,000.00"
      end

      visit users_budget_path(plan.public_id)
      assert_selector ".shell-pill-amount", exact_text: "$1,000.00"
      assert_selector "tr.data-table__group", text: "Credit Card Payments"
      within("tr.data-table__row", text: "Loc") do
        assert_selector "td[data-label=Available]", text: "$0.00"
      end

      visit new_users_budget_account_transaction_path(plan.public_id, account.public_id)
      assert_text "record a transfer or card payment"

      visit edit_users_budget_account_path(plan.public_id, account.public_id)
      assert_text "This account only has its starting balance."
      click_button "Delete account"
      assert_text "Account deleted."
      assert_predicate account.reload, :deleted?
      assert_predicate account.payment_category.reload, :deleted?
      assert_not visa.reload.deleted?, "other accounts are untouched"
      assert_not visa.payment_category.reload.deleted?
      assert_no_selector ".app-shell-account", text: "Loc"
      within(".app-shell-account", text: "Visa") { assert_text "$0.00" }
      assert_selector ".shell-pill-amount", exact_text: "$1,000.00"
    end
  end
end
