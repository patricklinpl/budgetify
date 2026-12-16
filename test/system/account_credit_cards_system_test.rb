require "application_system_test_case"

class AccountCreditCardsSystemTest < ApplicationSystemTestCase
  # #55 ACCT-02 [reference T]: two zero-opening credit cards each hold a zero
  # balance and one associated payment category; reloading must not duplicate
  # either.
  test "two zero-balance credit cards each keep one payment category" do
    travel_to Time.zone.local(2026, 12, 15, 12) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Credit card audit")

      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path

      [ "Visa", "Amex" ].each do |name|
        visit users_budget_path(plan.public_id)
        click_link "Add account"
        fill_in "Account nickname", with: name
        select "Credit Card", from: "Account type"
        fill_in "Current balance", with: "0"
        click_button "Add account"
        assert_text "Account added."
      end

      visa = Account.not_deleted.find_by!(budget_id: plan.id, name: "Visa")
      amex = Account.not_deleted.find_by!(budget_id: plan.id, name: "Amex")
      assert_equal 0, visa.balance
      assert_equal 0, amex.balance
      assert visa.payment_category.present?
      assert amex.payment_category.present?
      assert_equal 2, plan.categories.where.not(payment_account_id: nil).count

      within(".app-shell-account", text: "Visa") { assert_text "$0.00" }
      within(".app-shell-account", text: "Amex") { assert_text "$0.00" }

      visit users_budget_path(plan.public_id)
      assert_selector "tr.data-table__group", text: "Credit Card Payments"
      assert_card_row("Visa")
      assert_card_row("Amex")

      visit users_budget_path(plan.public_id)
      assert_equal 2, plan.categories.where.not(payment_account_id: nil).count
      assert_card_row("Visa")
      assert_card_row("Amex")
    end
  end

  private
    def assert_card_row(name)
      assert_selector ".budget-grid__label", exact_text: name, count: 1
      within("tr.data-table__row", text: name) do
        assert_selector "td[data-label=Available]", text: "$0.00"
      end
    end
end
