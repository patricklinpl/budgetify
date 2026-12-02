require "test_helper"

# #66 LOAN-08 [reference, captured 2026-12-02]: a $9,750 loan at 7% with a
# $400 payment from cash estimates $56.88 interest and leaves $9,406.88
# whether the loan was opened today or on an earlier month. (A Nov 30 loan
# that read a full-amount drop had a recorded interest in the month, which
# suppresses the estimate; see loan_payment_execution_test.rb.)
class LoanOpenMonthInterestTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @plan = users(:one).budgets.create!(name: "Household")
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Probe", "type" => "autoLoan", "balance" => -9_750_000 })
    @loan.update!(interest_rate: 7, minimum_payment: 300_000)
    @cash = Account.open!(budget: @plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 1_000_000 })
  end

  teardown { Rails.cache.clear }

  test "opened in the payment month: $56.88 estimated interest, $9,406.88 left" do
    @loan.record_loan_payment!(from_account: @cash, amount: 400_000, date: Date.current, request_id: SecureRandom.uuid)
    assert_equal(-9_406_880, @loan.reload.balance)
    assert_equal(-56_880, @loan.transactions.where(loan_kind: "interest_estimated").sum(:amount))
  end

  test "opened in an earlier month gives the same result" do
    @loan.transactions.where(opening_balance: true).update_all(date: Date.current.beginning_of_month - 60)
    @loan.record_loan_payment!(from_account: @cash, amount: 400_000, date: Date.current, request_id: SecureRandom.uuid)
    assert_equal(-9_406_880, @loan.reload.balance)
    assert_equal(-56_880, @loan.transactions.where(loan_kind: "interest_estimated").sum(:amount))
  end
end
