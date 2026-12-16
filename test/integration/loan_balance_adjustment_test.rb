require "test_helper"

class LoanBalanceAdjustmentTest < ActionDispatch::IntegrationTest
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
    @cash = @plan.accounts.create!(name: "Cash", type: "cash")
    @adj = "#{@base}/accounts/#{@loan.public_id}/adjust"
  end

  teardown { Rails.cache.clear }

  def rta
    MonthSerializer.new(@plan.reload, Date.current.beginning_of_month).as_json.fetch(:to_be_budgeted)
  end

  test "adjusting a loan's Today's Balance writes one adjustment row for the signed delta [reference]" do
    rta_before = rta
    cat_activity_before = @cat.month_categories.sum(:activity)

    assert_difference -> { Transaction.count }, +1 do
      post @adj, params: { adjustment: { balance: "9800" } }
    end
    assert_redirected_to "#{@base}?account=#{@loan.public_id}"

    row = @loan.transactions.not_deleted.order(:id).last
    assert_equal Account::ADJUSTMENT_PAYEE_NAME, row.payee.name
    assert_equal(-50_000, row.amount)            # owed rose by $50, like an opening outflow
    assert_equal Date.current, row.date
    assert_equal "cleared", row.cleared
    assert row.approved
    assert_nil row.loan_kind
    assert_nil row.category_id

    assert_equal(-9_800_000, @loan.reload.balance)

    # [engineering] the adjustment changes the loan balance only: no category
    # activity and no Ready to Assign effect.
    assert_equal cat_activity_before, @cat.reload.month_categories.sum(:activity)
    assert_equal rta_before, rta
  end

  test "a downward adjustment writes the inflow-side delta" do
    post @adj, params: { adjustment: { balance: "9500" } }
    row = @loan.transactions.not_deleted.order(:id).last
    assert_equal 250_000, row.amount
    assert_equal(-9_500_000, @loan.reload.balance)
  end

  test "an unchanged Today's Balance writes nothing" do
    assert_no_difference -> { Transaction.count } do
      post @adj, params: { adjustment: { balance: "9750" } }
    end
    assert_equal(-9_750_000, @loan.reload.balance)
  end

  test "a negative Today's Balance is refused [reference]" do
    assert_no_difference -> { Transaction.count } do
      post @adj, params: { adjustment: { balance: "-9750" } }
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "amount you owe"
    assert_equal(-9_750_000, @loan.reload.balance)
  end

  # [reference] change_balance/adjust_working_balance.json: refused until #405.
  test "a non-loan on-budget adjustment is categorized to Ready to Assign, unlike a loan's" do
    assert_difference -> { Transaction.count }, 1 do
      post "#{@base}/accounts/#{@cash.public_id}/adjust", params: { adjustment: { balance: "100" } }
    end
    assert_response :redirect
    row = @cash.transactions.not_deleted.sole
    assert_equal [ 100_000, Budget::INFLOW_CATEGORY_NAME, nil ], [ row.amount, row.category.name, row.memo ]
  end

  test "the edit page labels the field Today's Balance for loans" do
    get "#{@base}/accounts/#{@loan.public_id}/edit"
    assert_response :success
    assert_includes response.body, "Today's balance (the amount you owe)"
    assert_includes response.body, "adjustment transaction will be created automatically"
  end
end
