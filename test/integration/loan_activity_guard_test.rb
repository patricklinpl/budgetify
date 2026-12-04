require "test_helper"

# #66 LOAN-03: a loan interest/fee/credit row stays category-less on every write path.
class LoanActivityGuardTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @user = users(:one)
    @token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = @user.budgets.create!(name: "Household")
    @cat = @plan.category_groups.create!(name: "W").categories.create!(budget: @plan, name: "Car Cat")
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Car", "type" => "autoLoan", "balance" => -10_000_000 })
    @cash = @plan.accounts.create!(name: "Cash", type: "cash")
    @row = @loan.record_loan_activity!(kind: "fee", amount: 20_000, date: Date.current, memo: "fee", request_id: "g1")
    @base = "/users/budgets/#{@plan.public_id}/accounts/#{@loan.public_id}/transactions/#{@row.public_id}"
    @headers = { "Authorization" => "Bearer #{@token}" }
  end

  teardown { Rails.cache.clear }

  def assert_untouched
    assert_equal(-10_020_000, @loan.reload.balance)
    assert_nil @row.reload.category_id
    assert_nil @row.transfer_account_id
    assert_equal 0, @cat.month_categories.sum(:activity)
    assert_equal 0, @cash.reload.balance
  end

  def register_params(extra = {})
    { transaction: { date: Date.current.iso8601, payee: "", category_id: "", memo: "fee", outflow: "20", inflow: "" }.merge(extra) }
  end

  # [engineering] reviewer follow-up (#255): a charge row reached through
  # the ordinary register editor's URL is bounced to the charge editor (or
  # 404 for delete) before the form can drift the ledger; the charge editor
  # owns corrections (test/integration/loan_charge_edit_test.rb).
  test "register edit with a category is bounced to the charge editor" do
    patch @base, params: register_params(category_id: @cat.public_id)
    assert_redirected_to charge_edit_path
    assert_untouched
  end

  test "register edit with a transfer payee is bounced to the charge editor" do
    patch @base, params: register_params(payee: "To/From Cash")
    assert_redirected_to charge_edit_path
    assert_untouched
  end

  test "register corrections and delete move to the charge editor" do
    get "#{@base}/edit"
    assert_redirected_to charge_edit_path

    patch @base, params: register_params(memo: "fixed", outflow: "30")
    assert_redirected_to charge_edit_path
    assert_untouched

    delete @base
    assert_response :not_found
    assert_untouched
    assert_equal "g1", @row.reload.loan_request_id
  end

  def charge_edit_path
    "/users/budgets/#{@plan.public_id}/accounts/#{@loan.public_id}/loan_charges/#{@row.public_id}/edit"
  end

  test "API single and bulk updates cannot assign a category" do
    put "/v1/plans/#{@plan.public_id}/transactions/#{@row.public_id}", headers: @headers,
      params: { transaction: { category_id: @cat.public_id } }, as: :json
    assert_response :bad_request
    assert_untouched
    patch "/v1/plans/#{@plan.public_id}/transactions", headers: @headers,
      params: { transactions: [ { id: @row.public_id, category_id: @cat.public_id } ] }, as: :json
    assert_response :bad_request
    assert_untouched
  end

  test "the split editor cannot split a loan row" do
    other = @plan.category_groups.first.categories.create!(budget: @plan, name: "Other")
    rows = { "0" => { category_id: @cat.public_id, memo: "a", outflow: "12", inflow: "" }, "1" => { category_id: other.public_id, memo: "b", outflow: "8", inflow: "" } }
    patch "#{@base}/split", params: { split_action: "save", split: { outflow: "20", inflow: "", rows: rows } }
    assert_response :unprocessable_entity
    assert_untouched
    assert_equal 0, SubTransaction.where(transaction_id: @row.id).count
    assert_equal 0, other.month_categories.sum(:activity)
  end

  test "the model refuses a category or transfer on a loan row" do
    assert_not @row.update(category: @cat)
    assert_not @row.update(transfer_account: @cash)
    assert_untouched
    sub = SubTransaction.new(parent_transaction: @row, amount: -20_000, category: @cat)
    assert_not sub.valid?
  end
end
