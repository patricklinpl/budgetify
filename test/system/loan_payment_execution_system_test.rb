require "application_system_test_case"

# #66 LOAN-08 Slice B: a payment in a real browser holds the estimated
# interest and escrow back as side rows ([reference] figures, 2026-12-01
# capture). Synthetic data; the loan's opening row is back-dated so the
# payment month has a start balance.
class LoanPaymentExecutionSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    @plan = @user.budgets.create!(name: "Pay plan")
    group = @plan.category_groups.create!(name: "Wants")
    @cat = group.categories.create!(budget: @plan, name: "House Cat")
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Mortgage", "type" => "mortgage", "balance" => -1_000_000 })
    @loan.update!(interest_rate: 5, escrow: 20_000, paired_category: @cat)
    @loan.transactions.update_all(date: Date.new(2026, 11, 15))
    @cash = Account.open!(budget: @plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 500_000_000 })
    travel_to Date.new(2026, 12, 1)
  end

  teardown { travel_back }

  test "a mortgage payment holds estimated interest and escrow before principal" do
    visit edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    within("#loan-payment") do
      fill_in "Amount", with: "100"
      select "Cash", from: "From account"
      fill_in "Memo", with: "December payment"
    end
    settled_click_button_until "Record payment"
    assert_current_path %r{/users/budgets/#{@plan.public_id}}
    assert_text "Payment recorded from Cash."

    visit users_budget_account_transactions_path(@plan.public_id, @loan.public_id)
    assert_text "Estimated interest"
    assert_text "Escrow held"
    assert_text "December payment"
    save_screenshot("sb_mortgage_register.png")

    # [reference] $1,000 @5% escrow $20, payment $100: estimate $4.17,
    # escrow $20.00, principal $75.83, balance $924.17 owed.
    assert_equal(-924_170, @loan.reload.balance)
    assert_equal 499_900_000, @cash.reload.balance
    assert_equal(-4_170, @loan.transactions.not_deleted.find_by!(loan_kind: "interest_estimated").amount)
    assert_equal(-20_000, @loan.transactions.not_deleted.find_by!(loan_kind: "escrow").amount)
  end
end
