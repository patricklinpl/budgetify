require "application_system_test_case"

# #66 LOAN-08 Slice C2: the Edit Account page for a loan offers Today's
# Balance; changing it writes one automatic adjustment transaction dated
# today, cleared, changing the loan balance only. [reference] audit
# 2026-12-01, section 3. Synthetic data; date frozen for determinism.
class LoanBalanceAdjustmentSystemTest < ApplicationSystemTestCase
  setup do
    travel_to Date.new(2026, 12, 1)
    @user = users(:one)
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    @plan = @user.budgets.create!(name: "Household")
    group = @plan.category_groups.create!(name: "Wants")
    @cat = group.categories.create!(budget: @plan, name: "Car Cat")
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Car", "type" => "autoLoan", "balance" => -9_750_000 })
    @loan.update!(interest_rate: 6, minimum_payment: 300_000, paired_category: @cat)
  end

  teardown { travel_back }

  test "editing Today's Balance on a loan writes the adjustment row" do
    visit edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    assert_field "Today's balance (the amount you owe)", with: "$9,750.00"
    assert_text "adjustment transaction will be created automatically"
    save_screenshot("c2_todays_balance_prefilled.png")

    fill_in "Today's balance (the amount you owe)", with: "9,800"
    click_button "Adjust balance"
    assert_text "Balance adjusted."

    assert_equal(-9_800_000, @loan.reload.balance)
    row = @loan.transactions.not_deleted.order(:id).last
    assert_equal Account::ADJUSTMENT_PAYEE_NAME, row.payee.name
    assert_equal(-50_000, row.amount)
    assert_equal Date.current, row.date
    assert_equal "cleared", row.cleared
    assert_equal 0, @cat.reload.month_categories.sum(:activity)

    visit users_budget_account_transactions_path(@plan.public_id, @loan.public_id)
    assert_text "Manual Balance Adjustment"
    save_screenshot("c2_register_adjustment_row.png")
  end
end
