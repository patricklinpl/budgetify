require "test_helper"

# LOAN-06 (#66): a Debt Payment Target is created from the loan's Edit page,
# opens the paired category, and saving a monthly amount shows
# needed/assigned/underfunded on the grid while the earlier payment stays
# recorded. [reference] audit 2026-11-23: "Create Debt Payment Target opens
# paired category. Save 400 monthly => 400 needed / 0 assigned /
# 400 underfunded, prior payment 300 retained." Synthetic fixtures only.
class LoanPaymentTargetTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = @user.budgets.create!(name: "Household")
    @base = "/users/budgets/#{@plan.public_id}"
    group = @plan.category_groups.create!(name: "Wants")
    @cat = group.categories.create!(budget: @plan, name: "Car Cat")
    post "#{@base}/accounts", params: { account: { name: "Car", type: "autoLoan", balance: "10000", rate: "6", payment: "300", pair: "existing", pair_category: @cat.public_id } }
    @loan = @plan.accounts.find_by!(name: "Car")
    @cash = @plan.accounts.create!(name: "Cash", type: "cash")
    post "#{@base}/accounts/#{@loan.public_id}/loan_payment",
      params: { payment: { from_account_id: @cash.public_id, amount: "300", date: Date.current.iso8601, memo: "November payment", request_id: SecureRandom.uuid } }
    @target_path = "#{@base}/categories/#{@cat.public_id}/target"
  end

  teardown { Rails.cache.clear }

  test "the loan edit page opens the paired category's target page [reference]" do
    get "#{@base}/accounts/#{@loan.public_id}/edit"
    assert_select "#loan-payment-target" do
      assert_select "a[href=?]", @target_path, text: "Create Debt Payment Target"
    end

    get @target_path
    assert_select "p.shell-eyebrow", text: "Debt payment target"
    assert_select "label[for=target_amount]", text: "Pay every month"

    # a non-loan category keeps the monthly target editor
    other = @plan.category_groups.first.categories.create!(budget: @plan, name: "Groceries")
    get "#{@base}/categories/#{other.public_id}/target"
    assert_select "p.shell-eyebrow", text: "Monthly target"
    assert_select "label[for=target_amount]", text: "Set aside every month"
  end

  test "a loan without a paired category cannot hold a debt payment target" do
    post "#{@base}/accounts", params: { account: { name: "Pairfree", type: "autoLoan", balance: "5000", rate: "5", payment: "100" } }
    pairfree = @plan.accounts.find_by!(name: "Pairfree")
    get "#{@base}/accounts/#{pairfree.public_id}/edit"
    assert_select "#loan-payment-target" do
      assert_select "a", count: 0
      assert_select "p", text: /no paired category/
    end
  end

  test "saving 400 monthly shows 400 needed / 0 assigned / 400 underfunded and keeps the payment [reference]" do
    patch @target_path, params: { target: { amount: "400" } }
    assert_redirected_to @target_path
    follow_redirect!
    assert_select "p[role=status]", text: "Target saved."

    @cat.reload
    assert_equal "DEBT", @cat.goal_type
    assert_equal 1, @cat.goal_cadence
    assert_equal 400_000, @cat.goal_target
    assert_nil @cat.goal_target_date

    # [reference] 0 assigned of 400, 400 more needed this month on the grid.
    get @base
    row = css_select("tr.data-table__row").find { |r| r.at_css(".budget-grid__label")&.text&.strip == "Car Cat" }
    assert_equal "$0.00 assigned of $400.00 monthly payment", row.at_css(".budget-grid__need-text").text.strip
    assert_match(/\$400\.00 more needed this month/, row.text)

    # [reference] 400 underfunded: the 300 overspend and the 400 target need
    # resolve to the 400 target need (max of the two), not their sum.
    assert_equal 400_000, AutoAssign.underfunded_total(@plan)

    # [reference] the prior 300 payment is retained: balances, category
    # activity and both register rows unchanged by the target.
    assert_equal(-9_700_000, @loan.reload.balance)
    assert_equal(-300_000, @cash.reload.balance)
    assert_equal(-300_000, @cat.reload.month_categories.sum(:activity))
    source = @cash.transactions.not_deleted.find_by!(category_id: @cat.id)
    assert_equal "Payment: Car", source.payee.name
    assert_equal(-300_000, source.amount)
    assert_equal 300_000, source.transfer_transaction.amount

    # the target editor now shows the saved debt target and offers to adjust it
    get @target_path
    assert_select "p", text: /Target: \$400\.00 every month\./
    get "#{@base}/accounts/#{@loan.public_id}/edit"
    assert_select "a[href=?]", @target_path, text: "Review Debt Payment Target"
  end

  test "a debt target can be removed and rejects a zero amount" do
    patch @target_path, params: { target: { amount: "0" } }
    assert_response :unprocessable_entity
    assert_select "#target_amount-err", text: /Enter an amount above zero/
    assert_nil @cat.reload.goal_type

    patch @target_path, params: { target: { amount: "400" } }
    delete @target_path
    assert_redirected_to @target_path
    assert_nil @cat.reload.goal_type
    assert_nil @cat.goal_target

    # [reference] removing the target leaves the payment recorded.
    assert_equal(-9_700_000, @loan.reload.balance)
    assert_equal(-300_000, @cat.month_categories.sum(:activity))
  end

  test "the model refuses a debt target on a category with no open paired loan [engineering]" do
    plain = @plan.category_groups.first.categories.create!(budget: @plan, name: "Plain")
    error = assert_raises(MonthlyTarget::Refused) { MonthlyTarget.set_debt!(plain, 400_000, month: Date.current.beginning_of_month) }
    assert_equal "A debt payment target belongs on a category paired with an open loan account.", error.message

    # closing the loan un-pairs the category for targeting purposes
    @loan.update!(closed: true)
    assert_not @cat.reload.loan_paired?
    assert_raises(MonthlyTarget::Refused) { MonthlyTarget.set_debt!(@cat, 400_000, month: Date.current.beginning_of_month) }
  end

  test "a debt target does not replace a different kind of target [engineering]" do
    @cat.update!(goal_type: "NEED", goal_cadence: 1, goal_target: 50_000)
    error = assert_raises(MonthlyTarget::Refused) { MonthlyTarget.set_debt!(@cat, 400_000, month: Date.current.beginning_of_month) }
    assert_equal "This category has a different kind of target. Remove it first; replacing it is not built.", error.message
    assert_equal "NEED", @cat.reload.goal_type
  end
end
