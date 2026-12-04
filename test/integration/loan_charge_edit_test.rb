require "test_helper"

# LOAN-07 (#66): Edit Charge / Delete Charge for a recorded loan charge.
# [reference] audit 2026-11-23: "Click existing fee20 activity opens Edit
# Charge; change21 and save => debt9750->9751, Other Activity -10000->-10001,
# cash/payment/paired category unchanged. Reopen persists21; restore20
# =>9750. Create disposable1.11 fee =>9751.11; reopen Delete Charge removes
# immediately without a second confirmation. Reload confirms9750, original
# fee20 retained, disposable row absent." Synthetic fixtures only.
class LoanChargeEditTest < ActionDispatch::IntegrationTest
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
      params: { payment: { from_account_id: @cash.public_id, amount: "270", date: Date.current.iso8601, memo: "down payment", request_id: SecureRandom.uuid } }
    post "#{@base}/accounts/#{@loan.public_id}/loan_activity",
      params: { activity: { kind: "fee", amount: "20", date: Date.current.iso8601, memo: "orig fee", request_id: SecureRandom.uuid } }
    @fee = @loan.transactions.find_by!(loan_kind: "fee")
    @loan.reload
    @cash.reload
    @charge_path = "#{@base}/accounts/#{@loan.public_id}/loan_charges/#{@fee.public_id}"
  end

  teardown { Rails.cache.clear }

  test "the register opens Edit Charge for a loan charge row" do
    get "#{@base}/accounts/#{@loan.public_id}/transactions"
    assert_response :success
    assert_select "a[href=?]", "#{@charge_path}/edit", text: "Edit"

    get "#{@charge_path}/edit"
    assert_response :success
    assert_select "h1", text: "Car: Fee"
    assert_select "input#charge_amount[value=?]", "20.00"
    assert_select "input#charge_memo[value=?]", "orig fee"
  end

  test "saving a new amount moves only the loan balance, and persists across renders" do
    before_loan = @loan.balance
    before_cash = @cash.balance
    category_snapshot = @cat.month_categories.order(:month).pluck(:month, :budgeted, :activity)

    patch @charge_path, params: { charge: { amount: "21", date: Date.current.iso8601, memo: "orig fee" } }
    assert_redirected_to "#{@base}/accounts/#{@loan.public_id}/transactions"

    # a fee grows the debt by its amount: +1 moves the balance -1
    assert_equal before_loan - 1_000, @loan.reload.balance
    assert_equal before_cash, @cash.reload.balance
    assert_equal category_snapshot, @cat.month_categories.order(:month).pluck(:month, :budgeted, :activity)
    assert_equal(-21_000, @fee.reload.amount)

    # reopening shows the saved value
    get "#{@charge_path}/edit"
    assert_select "input#charge_amount[value=?]", "21.00"

    # restoring 20 returns the debt
    patch @charge_path, params: { charge: { amount: "20", date: Date.current.iso8601, memo: "orig fee" } }
    assert_equal before_loan, @loan.reload.balance
    assert_equal(-20_000, @fee.reload.amount)
  end

  test "Delete Charge removes the row immediately with no confirmation step" do
    post "#{@base}/accounts/#{@loan.public_id}/loan_activity",
      params: { activity: { kind: "fee", amount: "1.11", date: Date.current.iso8601, memo: "disposable", request_id: SecureRandom.uuid } }
    disposable = @loan.transactions.find_by!(memo: "disposable")
    before = @loan.reload.balance

    delete "#{@base}/accounts/#{@loan.public_id}/loan_charges/#{disposable.public_id}"
    assert_redirected_to "#{@base}/accounts/#{@loan.public_id}/transactions"
    follow_redirect!
    assert_response :success

    assert_nil @loan.transactions.not_deleted.find_by(memo: "disposable")
    assert disposable.reload.deleted?
    assert_equal before + 1_110, @loan.reload.balance
    # the original fee is retained
    assert_equal(-20_000, @fee.reload.amount)
  end

  test "validation refuses bad input and writes nothing" do
    before = @loan.balance
    patch @charge_path, params: { charge: { amount: "0", date: Date.current.iso8601, memo: "" } }
    assert_response :unprocessable_entity
    assert_select ".form-errors", text: /amount above zero/

    patch @charge_path, params: { charge: { amount: "21", date: (Date.current + 1).iso8601, memo: "" } }
    assert_response :unprocessable_entity
    assert_select ".form-errors", text: /cannot be in the future/
    assert_equal before, @loan.reload.balance
    assert_equal(-20_000, @fee.reload.amount)
  end

  test "a charge keeps its category-less invariant through the ordinary editor path" do
    # the writer refuses to attach a category or transfer to a loan charge row
    assert_raises(TransactionWriter::Invalid) do
      TransactionWriter.new(@plan).update!(@fee, { "amount" => -21_000, "category_id" => @cat.id }, rebuild_subs: false)
    end
    assert @fee.reload.category_id.nil?
  end

  # Reviewer follow-up (#255): a charge row reached through the ordinary
  # transaction editor's URL must not take an ordinary save or delete; the
  # form would let the sign and payee drift from the loan ledger.
  test "the ordinary transaction editor bounces loan charge rows" do
    ordinary = "#{@base}/accounts/#{@loan.public_id}/transactions/#{@fee.public_id}"

    get "#{ordinary}/edit"
    assert_redirected_to "#{@charge_path}/edit"

    patch ordinary, params: { transaction: { date: Date.current.iso8601, amount: "-999", memo: "drift" } }
    assert_redirected_to "#{@charge_path}/edit"
    assert_equal(-20_000, @fee.reload.amount)
    assert_equal "orig fee", @fee.memo

    delete ordinary
    assert_response :not_found
    assert_not @fee.reload.deleted?
    assert_equal(-9_800_000, @loan.reload.balance)
  end
end
