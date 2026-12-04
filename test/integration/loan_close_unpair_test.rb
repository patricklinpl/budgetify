require "test_helper"

# #66 LOAN-08 close/reopen [reference, captured 2026-12-01 and 2026-12-02,
# no escrow and $50 escrow]: closing zeroes the loan with an adjustment for
# the whole balance, UNPAIRS the category and deletes its debt target; the
# loan keeps rate, minimum and escrow; reopening and re-pairing restore the
# pairing only.
class LoanCloseUnpairTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = @user.budgets.create!(name: "Household")
    @base = "/users/budgets/#{@plan.public_id}"
    group = @plan.category_groups.create!(name: "Debt")
    @cat = group.categories.create!(budget: @plan, name: "Loan Payment")
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Car", "type" => "autoLoan", "balance" => -9_750_000 })
    @loan.update!(interest_rate: 6, minimum_payment: 300_000, paired_category: @cat)
    @cat.update!(goal_type: "DEBT", goal_cadence: 1, goal_cadence_frequency: 1, goal_target: 400_000, goal_day: 31)
  end

  teardown { Rails.cache.clear }

  def register_path = "#{@base}/accounts/#{@loan.public_id}/transactions"

  test "closing unpairs the category and deletes its debt target, keeping rate and minimum [reference]" do
    post "#{@base}/accounts/#{@loan.public_id}/close"
    @loan.reload
    assert @loan.closed
    assert_equal 0, @loan.balance
    assert_nil @loan.paired_category_id
    @cat.reload
    assert_nil @cat.goal_type
    assert_nil @cat.goal_target
    assert_equal [ BigDecimal("6"), 300_000 ], [ @loan.interest_rate, @loan.minimum_payment ]
  end

  test "an escrowed loan closes for the escrow-inclusive balance and keeps its escrow [reference]" do
    @loan.update!(type: "mortgage", escrow: 50_000)
    @loan.sync_escrow_hold!(50_000)
    assert_equal(-9_800_000, @loan.reload.balance)
    post "#{@base}/accounts/#{@loan.public_id}/close"
    @loan.reload
    assert_equal 0, @loan.balance
    assert_equal 9_800_000, @loan.transactions.not_deleted.order(:id).last.amount
    assert_equal 50_000, @loan.escrow
    assert_nil @loan.paired_category_id
    assert_nil @cat.reload.goal_target
  end

  test "a closed loan shows the stat strip with -- payoff, the celebration and the pairing prompt [reference]" do
    post "#{@base}/accounts/#{@loan.public_id}/close"
    get register_path
    assert_select ".loan-banner--celebrate", /Another debt bites the dust\./
    assert_select ".loan-banner", /Pair your loan and get more out of your plan/
    assert_equal "--", css_select(".loan-stat__value").last.text
    assert_equal "$0.00", css_select(".loan-stat__value").first.text
  end

  test "reopening leaves the loan at zero and unpaired; re-pairing restores the pairing, not the target [reference]" do
    post "#{@base}/accounts/#{@loan.public_id}/close"
    post "#{@base}/accounts/#{@loan.public_id}/reopen"
    @loan.reload
    assert_not @loan.closed
    assert_equal 0, @loan.balance
    assert_nil @loan.paired_category_id
    @loan.update!(paired_category: @cat)
    assert_equal @loan.id, @cat.reload.paired_loan_account.id
    assert_not MonthlyTarget.debt?(@cat)
  end

  test "a paired open loan shows neither the celebration nor the pairing banner [reference]" do
    get register_path
    assert_select ".loan-banner--celebrate", false
    assert_select ".loan-banner[aria-label='Pair your loan']", false
  end

  test "closing keeps a non-debt goal on the paired category [engineering]" do
    @cat.update!(goal_type: "NEED", goal_cadence: 1, goal_target: 100_000)
    post "#{@base}/accounts/#{@loan.public_id}/close"
    assert_equal 100_000, @cat.reload.goal_target
    assert_nil @loan.reload.paired_category_id
  end
end
