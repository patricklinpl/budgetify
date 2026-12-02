require "test_helper"

# The header reads the register's real rows: a payment recorded through the
# app moves the loan, and the displayed date follows the same rule.
class LoanPayoffHeaderHelperTest < ActionView::TestCase
  include LoanSimulatorHelper

  setup do
    @user = users(:one)
    @plan = @user.budgets.create!(name: "Household")
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Car", "type" => "autoLoan", "balance" => -9_750_000 })
    @loan.update!(interest_rate: 6, minimum_payment: 400_000)
    @cash = Account.open!(budget: @plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 1_000_000 })
    @loan.transactions.update_all(date: Date.current.beginning_of_month - 2.months)
  end

  def pay(amount, memo)
    @loan.record_loan_payment!(from_account: @cash, amount: amount, date: Date.current, memo: memo, request_id: "rid-#{memo}")
  end

  test "payments at or below target leave the date, above target moves it [reference]" do
    baseline = loan_payoff_header(@loan.reload)
    assert_match(/\A[A-Z][a-z]{2} \d{4}\z/, baseline)
    pay(200_000, "low")
    assert_equal baseline, loan_payoff_header(@loan.reload)
    pay(450_000, "high")
    assert_not_equal baseline, loan_payoff_header(@loan.reload)
  end

  test "no date for a loan without a rate [engineering]" do
    @loan.update!(interest_rate: nil)
    assert_nil loan_payoff_header(@loan.reload)
  end
end
