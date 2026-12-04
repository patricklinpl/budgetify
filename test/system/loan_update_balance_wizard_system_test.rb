require "application_system_test_case"

# #66 LOAN-08 (#298): the Update Balance wizard walks all five steps in a
# real browser [reference, captured 2026-12-02]. This is the test that
# catches Turbo ignoring a 200 re-render on a form POST: every step
# transition must visibly advance. Synthetic data; date frozen for
# determinism.
class LoanUpdateBalanceWizardSystemTest < ApplicationSystemTestCase
  setup do
    travel_to Date.new(2026, 12, 2)
    @user = users(:one)
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    @plan = @user.budgets.create!(name: "Household")
    group = @plan.category_groups.create!(name: "Wants")
    @cat = group.categories.create!(budget: @plan, name: "Car Cat")
    @loan = Account.open!(budget: @plan, attributes: { "name" => "TEST Auto Loan", "type" => "autoLoan", "balance" => -9_750_000 })
    @loan.update!(interest_rate: 6, minimum_payment: 300_000, paired_category: @cat)
  end

  teardown { travel_back }

  test "the No path walks all five steps and commits the adjustment and rate" do
    visit users_budget_account_balance_update_path(@plan.public_id, @loan.public_id)
    assert_text "Is your current balance at your lender"
    assert_text "-$9,750.00"

    click_button "No"
    assert_text "Current balance at your financial institution"
    fill_in "Current balance at your financial institution", with: "-9751"

    click_button "Next"
    assert_text "Difference"
    assert_text "-$1.00"
    assert_text "The balance recorded in Budgetify doesn't match your account"
    assert_field "Interest rate", with: "6"

    fill_in "Interest rate", with: "5.5"
    click_button "Next"
    assert_text "we'll create a balance adjustment to get you back on track"
    assert_text "Balance Adjustment"
    assert_text "Your interest rate has been changed to 5.5% for December and going forward."

    click_button "Next"
    assert_text "Your balance has been updated! Time for the reconciliation dance."

    click_link "Done"
    assert_text "Entered automatically by Budgetify"

    row = @loan.transactions.not_deleted.order(:id).last
    assert_equal Account::WIZARD_ADJUSTMENT_MEMO, row.memo
    assert_equal(-1_000, row.amount)
    assert_equal(-9_751_000, @loan.reload.balance)
    assert_equal BigDecimal("5.5"), @loan.interest_rate
    assert @loan.balance_checked_at.present?
  end

  test "the Yes path posts no transaction and lands on the success step" do
    visit users_budget_account_balance_update_path(@plan.public_id, @loan.public_id)
    assert_no_difference -> { Transaction.count } do
      click_button "Yes"
      assert_text "Your balance has been updated! Time for the reconciliation dance."
    end
    assert @loan.reload.balance_checked_at.present?
    assert_equal(-9_750_000, @loan.balance)
  end
end
