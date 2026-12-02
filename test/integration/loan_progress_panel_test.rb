require "test_helper"

class LoanProgressPanelTest < ActionDispatch::IntegrationTest
  setup do
    user = users(:one)
    post session_path, params: { email_address: user.email_address, password: "password" }
    @plan = user.budgets.create!(name: "Household")
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Car", "type" => "autoLoan", "balance" => -9_750_000 })
    @loan.update!(interest_rate: 7, minimum_payment: 300_000)
    @cash = Account.open!(budget: @plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 1_000_000 })
  end

  def page = get("/users/budgets/#{@plan.public_id}/accounts/#{@loan.public_id}/transactions")

  test "a loan with no payments opens expanded with Balance Remaining 100.0 percent and the payoff footer [reference]" do
    page
    assert_select "details.loan-progress[open]"
    assert_select ".loan-progress__remaining strong", /\$9,750/
    assert_select ".loan-progress__remaining", /\(100\.0%\)/
    assert_select ".loan-progress__footer", /\$300\.00 will pay off this loan in 3 yrs, 1 mo/
    assert_select ".loan-progress__paid", false
  end

  test "a $400 payment on 9750 at 7 percent reads $343 (3.5%) Paid So Far, 96.5 percent remaining [reference]" do
    # [reference, captured 2026-12-02] same result whether the loan opened this month or earlier.
    @loan.record_loan_payment!(from_account: @cash, amount: 400_000, date: Date.current)
    page
    assert_select "details.loan-progress:not([open])"
    assert_select ".loan-progress__paid", /\$343 \(3\.5%\) Paid So Far/
    assert_select ".loan-progress__remaining", /\(96\.5%\)/
    assert_select ".loan-progress__footer", /2 yrs, 11 mos/
  end

  test "a closed loan shows the row collapsed with no payoff footer [engineering]" do
    @loan.close!
    page
    assert_select "details.loan-progress:not([open])"
    assert_select ".loan-progress__footer", false
  end

  test "a cash account has no progress panel" do
    get "/users/budgets/#{@plan.public_id}/accounts/#{@cash.public_id}/transactions"
    assert_select ".loan-progress", false
  end
end
