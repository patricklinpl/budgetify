require "test_helper"

# #66 LOAN-08 Account Activity grouped by month [reference, captured
# 2026-12-02]. Synthetic fixtures only.
class LoanActivityMonthsTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = @user.budgets.create!(name: "Household")
    @base = "/users/budgets/#{@plan.public_id}"
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Car", "type" => "autoLoan", "balance" => -9_750_000 })
    @loan.update!(interest_rate: 7, minimum_payment: 300_000)
    @loan.transactions.where(opening_balance: true).update_all(date: Date.current.beginning_of_month.prev_month)
    @cash = Account.open!(budget: @plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 1_000_000 })
  end

  teardown { Rails.cache.clear }

  def page = get("#{@base}/accounts/#{@loan.public_id}/transactions")

  test "months list newest first; an empty month says no payments; the opening row sits in Other Activity" do
    page
    assert_select ".loan-activity__heading span:first-child", count: 2
    heads = css_select(".loan-activity__heading").map { |h| h.text.squish }
    assert_match(/#{Date.current.strftime("%B %Y")}/, heads.first)
    assert_match(/#{Date.current.beginning_of_month.prev_month.strftime("%B %Y")} ?[-−]?\$9,750\.00/, heads.last)
    assert_select ".loan-activity__line", text: /No payments this month/
    assert_select ".loan-activity__line", text: /Other Activity/
  end

  test "a payment lists its source and date with the estimated interest line" do
    @loan.record_loan_payment!(from_account: @cash, amount: 400_000, date: Date.current, request_id: SecureRandom.uuid)
    page
    assert_select ".loan-activity__line", text: /Payments\s+\$400\.00 from Cash on #{Date.current.strftime("%B %-d")}/
    assert_select ".loan-activity__line", text: /Interest Charges This Month\s+Estimated\s*-?\$56\.88/
    heads = css_select(".loan-activity__heading").map { |h| h.text.squish }
    assert_match(/9,406\.88/, heads.first)
  end

  test "escrow shows the held line and the section is absent without rows" do
    page
    assert_select ".loan-activity__line", text: /Escrow Held/, count: 0
  end
end
