require "test_helper"

# #66 LOAN-08 item 8: Edit Balance Adjustment dialog. [reference, captured
# 2026-12-02] the adjustment's Other Activity row opens the dialog with the
# explainer text, fields Date / Balance Adjustment Amount / Memo, and
# buttons Delete Adjustment (red) / Cancel / Save; Delete Adjustment
# removes the row. Brand name substituted in the text [engineering].
class BalanceAdjustmentEditTest < ActionDispatch::IntegrationTest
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
    post "#{@base}/accounts/#{@loan.public_id}/adjust", params: { adjustment: { balance: "9800" } }
    @row = @loan.transactions.not_deleted.order(:id).last
    @editor = "#{@base}/accounts/#{@loan.public_id}/balance_adjustments/#{@row.public_id}/edit"
  end

  teardown { Rails.cache.clear }

  test "the generic transaction editor redirects an adjustment to its own editor [reference]" do
    get "#{@base}/accounts/#{@loan.public_id}/transactions/#{@row.public_id}/edit"
    assert_redirected_to @editor
  end

  test "the editor shows the reference text, the three fields, and the three buttons [reference]" do
    get @editor
    assert_response :success
    assert_includes response.body, "Edit Balance Adjustment"
    assert_includes response.body, "made this adjustment during a balance update. After editing, make sure you update your balance again"
    assert_includes response.body, "still matches your financial institution"
    assert_includes response.body, "Balance Adjustment Amount"
    assert_includes response.body, "Memo"
    assert_includes response.body, "Delete Adjustment"
    assert_includes response.body, "Cancel"
    # The register amount is shown signed: owed rose by $50.
    assert_includes response.body, "-50.00"
  end

  test "saving a new amount moves only the loan balance; memo and date save [reference]" do
    cat_activity_before = @cat.month_categories.sum(:activity)
    patch "#{@base}/accounts/#{@loan.public_id}/balance_adjustments/#{@row.public_id}", params: {
      adjustment: { amount: "-100.00", date: Date.current.iso8601, memo: "Closed Account" }
    }
    assert_redirected_to "#{@base}/accounts/#{@loan.public_id}/transactions"
    @row.reload
    assert_equal(-100_000, @row.amount)
    assert_equal "Closed Account", @row.memo
    assert_equal(-9_850_000, @loan.reload.balance)
    assert_equal cat_activity_before, @cat.reload.month_categories.sum(:activity)
  end

  test "a bad amount or a zero amount keeps the row and shows an error" do
    patch "#{@base}/accounts/#{@loan.public_id}/balance_adjustments/#{@row.public_id}", params: {
      adjustment: { amount: "abc", date: Date.current.iso8601, memo: "" }
    }
    assert_response :unprocessable_entity
    assert_includes response.body, "Enter the adjustment amount as a number"

    patch "#{@base}/accounts/#{@loan.public_id}/balance_adjustments/#{@row.public_id}", params: {
      adjustment: { amount: "0", date: Date.current.iso8601, memo: "" }
    }
    assert_response :unprocessable_entity
    assert_includes response.body, "Delete Adjustment"
    assert_equal(-50_000, @row.reload.amount)
    assert_equal(-9_800_000, @loan.reload.balance)
  end

  test "Delete Adjustment removes the row and restores the balance [reference]" do
    assert_difference -> { Transaction.not_deleted.count }, -1 do
      delete "#{@base}/accounts/#{@loan.public_id}/balance_adjustments/#{@row.public_id}"
    end
    assert_redirected_to "#{@base}/accounts/#{@loan.public_id}/transactions"
    assert_equal(-9_750_000, @loan.reload.balance)
  end

  test "the Other Activity row links to the editor [reference]" do
    get "#{@base}/accounts/#{@loan.public_id}/transactions"
    assert_response :success
    assert_includes response.body, @editor
  end

  test "the generic destroy of an adjustment is refused" do
    assert_no_difference -> { Transaction.not_deleted.count } do
      delete "#{@base}/accounts/#{@loan.public_id}/transactions/#{@row.public_id}"
    end
    assert_response :not_found
  end

  test "an ordinary transaction is not an adjustment row" do
    ordinary = @loan.transactions.not_deleted.where.not(id: @row.id).order(:id).first
    refute ordinary.balance_adjustment?
    assert @row.balance_adjustment?
  end
end
