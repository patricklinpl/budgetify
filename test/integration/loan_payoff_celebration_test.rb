require "test_helper"

# #66 LOAN-08 (#302): the loan payoff celebration [reference, captured
# 2026-12-02 on the YNAB test plan]. Brand name substituted in the modal
# heading [engineering]. The trigger was captured via a balance adjustment;
# a real payment reaching $0 is [engineering, unverified]. "Share Your Win"
# is omitted: its destination was never captured and the flow is owned by
# separate work.
class LoanPayoffCelebrationTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = @user.budgets.create!(name: "Household")
    @base = "/users/budgets/#{@plan.public_id}"
    group = @plan.category_groups.create!(name: "Wants")
    @cat = group.categories.create!(budget: @plan, name: "Car Cat")
    post "#{@base}/accounts", params: { account: { name: "Car", type: "autoLoan", balance: "9750", rate: "6", payment: "300", pair: "existing", pair_category: @cat.public_id } }
    @loan = @plan.accounts.find_by!(name: "Car")
    @register = "#{@base}/accounts/#{@loan.public_id}/transactions"
    # $250 Paid So Far, like the capture: a transfer in from a cash account.
    cash = @plan.accounts.create!(name: "Cash", type: "cash")
    payee = @plan.payees.create!(name: "Transfer")
    @plan.transactions.create!(account: @loan, payee: payee, transfer_account: cash, date: Date.new(2026, 11, 15),
      amount: 250_000, cleared: "cleared", approved: true).apply_amounts!(+1)
    @loan.reload
  end

  teardown { Rails.cache.clear }

  test "no banner at a nonzero balance [reference]" do
    get @register
    assert_response :success
    assert_not_includes response.body, "Another debt bites the dust."
  end

  test "reaching $0.00 arms the banner above Your Loan's Progress with the captured copy [reference]" do
    @loan.adjust_balance!(0)
    get @register
    assert_response :success
    assert_includes response.body, "Another debt bites the dust."
    assert_includes response.body, "This calls for confetti. We're loading the cannon."
    assert_includes response.body, "Let's Celebrate"
    assert_includes response.body, "Remaining Balance"
    assert_select ".loan-progress__paid", /\$250 \(100\.0%\) Paid So Far/
    assert response.body.index("Another debt bites the dust.") < response.body.index("Your Loan's Progress"),
      "the banner belongs above Your Loan's Progress [reference]"
    assert_select "[aria-label='Loan paid off']", count: 1
  end

  test "the Celebrate modal carries the captured copy and omits Share Your Win [reference]" do
    @loan.adjust_balance!(0)
    get @register
    assert_includes response.body, "Celebrate your Budgetify win!"
    assert_includes response.body, "You paid off $250."
    assert_includes response.body, "Make this moment a memory by sharing it."
    assert_includes response.body, "Not Now"
    assert_not_includes response.body, "Share Your Win"
  end

  test "the modal keeps real cents in the paid figure [engineering, unverified: the capture's figure was whole dollars]" do
    payee = @plan.payees.create!(name: "Transfer cents")
    cash = @plan.accounts.find_by!(name: "Cash")
    @plan.transactions.create!(account: @loan, payee: payee, transfer_account: cash, date: Date.new(2026, 11, 20),
      amount: 500, cleared: "cleared", approved: true).apply_amounts!(+1)
    @loan.adjust_balance!(0)
    get @register
    assert_includes response.body, "You paid off $250.50."
  end

  test "Not Now dismisses the prompt and it stays gone [reference]" do
    @loan.adjust_balance!(0)
    post "#{@base}/accounts/#{@loan.public_id}/dismiss_banner", params: { banner: "celebration" }
    assert_redirected_to @register
    assert @loan.reload.celebration_dismissed_at.present?

    get @register
    assert_not_includes response.body, "Another debt bites the dust."
    get @register
    assert_not_includes response.body, "Another debt bites the dust."
  end

  test "a nonzero adjustment does not arm the prompt [reference]" do
    @loan.adjust_balance!(-9_000_000)
    assert_nil @loan.reload.paid_off_at
    get @register
    assert_not_includes response.body, "Another debt bites the dust."
  end

  test "a payment row reaching $0 arms the prompt [engineering, unverified]" do
    payee = @plan.payees.create!(name: "Transfer 2")
    cash = @plan.accounts.find_by!(name: "Cash")
    @plan.transactions.create!(account: @loan, payee: payee, transfer_account: cash, date: Date.current,
      amount: 9_500_000, cleared: "cleared", approved: true).apply_amounts!(+1)
    assert_equal 0, @loan.reload.balance
    assert @loan.paid_off_at.present?
  end

  test "the prompt arms once: leaving and returning to $0 does not re-arm after dismissal [engineering, unverified]" do
    @loan.adjust_balance!(0)
    armed_at = @loan.reload.paid_off_at
    @loan.update!(celebration_dismissed_at: Time.current)
    @loan.adjust_balance!(-100_000)
    @loan.adjust_balance!(0)
    assert_equal armed_at, @loan.reload.paid_off_at
    get @register
    assert_not_includes response.body, "Another debt bites the dust."
  end
end
