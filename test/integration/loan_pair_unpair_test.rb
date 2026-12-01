require "test_helper"

class LoanPairUnpairTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = @user.budgets.create!(name: "Household")
    @base = "/users/budgets/#{@plan.public_id}"
    group = @plan.category_groups.create!(name: "Wants")
    @cat = group.categories.create!(budget: @plan, name: "Car Cat")
    @other = group.categories.create!(budget: @plan, name: "Other Cat")
    post "#{@base}/accounts", params: { account: { name: "Car", type: "autoLoan", balance: "9750", rate: "6", payment: "300", pair: "existing", pair_category: @cat.public_id } }
    @loan = @plan.accounts.find_by!(name: "Car")
    @cash = @plan.accounts.create!(name: "Cash", type: "cash")
    @acct = "#{@base}/accounts/#{@loan.public_id}"
  end

  teardown { Rails.cache.clear }

  def rta
    MonthSerializer.new(@plan.reload, Date.current.beginning_of_month).as_json.fetch(:to_be_budgeted)
  end

  def save(pair_category: :missing)
    params = { account: { name: "Car", note: "", rate: "6", payment: "300" } }
    params[:account][:pair_category] = pair_category unless pair_category == :missing
    patch @acct, params: params
  end

  def assert_nothing_moved
    assert_equal(-9_750_000, @loan.reload.balance)
    assert_equal 1, @loan.transactions.not_deleted.count   # the opening row only
    assert_equal 0, @cat.reload.month_categories.sum(:activity)
    assert_equal 0, @other.reload.month_categories.sum(:activity)
  end

  test "unpairing moves nothing [reference]" do
    rta_before = rta
    save(pair_category: "")
    assert_redirected_to "#{@base}?account=#{@loan.public_id}"
    assert_nil @loan.reload.paired_category_id
    assert_nothing_moved
    assert_equal rta_before, rta
  end

  test "pairing an unpaired loan moves nothing [reference]" do
    save(pair_category: "")
    assert_nil @loan.reload.paired_category_id

    rta_before = rta
    save(pair_category: @other.public_id)
    assert_equal @other.id, @loan.reload.paired_category_id
    assert_nothing_moved
    assert_equal rta_before, rta
  end

  test "changing the pairing moves nothing and a debt target on the old category stays [engineering]" do
    MonthlyTarget.set_debt!(@cat, 400_000, month: Date.new(2026, 12, 1))
    save(pair_category: @other.public_id)
    assert_equal @other.id, @loan.reload.paired_category_id
    assert MonthlyTarget.debt?(@cat.reload), "the old category keeps its target"
    assert_nothing_moved
  end

  test "an unknown or ineligible category is refused with nothing written" do
    save(pair_category: "nope-not-real")
    assert_response :unprocessable_entity
    assert_includes response.body, "Choose a category to pair, or leave the loan unpaired."
    assert_equal @cat.id, @loan.reload.paired_category_id
  end

  test "after unpairing, a payment touches no category; after re-pairing it hits the new one [engineering]" do
    save(pair_category: "")
    post "#{@acct}/loan_payment", params: { payment: { from_account_id: @cash.public_id, amount: "100", date: Date.current.iso8601, request_id: SecureRandom.uuid } }
    assert_response :redirect
    assert_equal 0, @cat.reload.month_categories.sum(:activity)

    save(pair_category: @other.public_id)
    post "#{@acct}/loan_payment", params: { payment: { from_account_id: @cash.public_id, amount: "100", date: Date.current.iso8601, request_id: SecureRandom.uuid } }
    assert_response :redirect
    assert_equal(-100_000, @other.reload.month_categories.sum(:activity))
  end
end
