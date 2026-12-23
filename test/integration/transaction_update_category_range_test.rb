require "test_helper"

class TransactionUpdateCategoryRangeTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    user = User.create!(email_address: "range-updates@example.test", password: "password123")
    token = user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    @headers = { "Authorization" => "Bearer #{token}" }
    @plan = user.budgets.create!(name: "Synthetic update range")
    accounts = %w[One Two].map { |name| @plan.accounts.create!(name: name, type: "checking") }
    group = @plan.category_groups.create!(name: "Categories")
    @category = group.categories.create!(budget: @plan, name: "Groceries")
    @path = "/v1/plans/#{@plan.public_id}/transactions"
    @items = accounts.map do |account|
      post @path, params: { transaction: { account_id: account.public_id, category_id: @category.public_id, date: Date.current.iso8601, amount: -1, memo: "Original" } }, headers: @headers, as: :json
      assert_response :created
      response.parsed_body.dig("data", "transaction", "id")
    end
  end

  teardown { Rails.cache.clear }

  test "PUT across category activity boundary" do
    before = ledger
    url = "#{@path}/#{@items.last}"
    put url, params: { transaction: { amount: Account::AMOUNT_RANGE.begin, payee_name: "No partial payee" } }, headers: @headers, as: :json
    assert_range_refusal
    assert_equal before, ledger

    put url, params: { transaction: { amount: Account::AMOUNT_RANGE.begin + 1 } }, headers: @headers, as: :json
    assert_response :ok
    assert_equal Account::AMOUNT_RANGE.begin + 1, response.parsed_body.dig("data", "transaction", "amount")
    assert_equal Account::AMOUNT_RANGE.begin, @category.month_categories.find_by!(month: Date.current.beginning_of_month).activity
  end

  test "PATCH rolls back earlier changes when category activity exceeds the boundary" do
    before = ledger
    entries = [ { id: @items.first, memo: "Edited first", payee_name: "New payee" }, { id: @items.last, amount: Account::AMOUNT_RANGE.begin } ]
    patch @path, params: { transactions: entries }, headers: @headers, as: :json
    assert_range_refusal
    assert_equal before, ledger

    entries.last[:amount] = Account::AMOUNT_RANGE.begin + 1
    patch @path, params: { transactions: entries }, headers: @headers, as: :json
    assert_response :ok
    data = response.parsed_body.fetch("data")
    assert_equal @items, data.fetch("transaction_ids")
    assert_equal "Edited first", data.fetch("transactions").first.fetch("memo")
    assert_equal Account::AMOUNT_RANGE.begin + 1, data.fetch("transactions").last.fetch("amount")
    assert_equal Account::AMOUNT_RANGE.begin, @category.month_categories.find_by!(month: Date.current.beginning_of_month).activity
  end

  private
    def assert_range_refusal
      assert_response :bad_request
      assert_equal "application/json", response.media_type
      assert_equal({ "id" => "400", "name" => "bad_request", "detail" => "The transaction would put monthly category activity outside the supported amount range." }, response.parsed_body.fetch("error"))
    end

    def ledger
      [ @plan.reload.server_knowledge, @plan.accounts.order(:id).pluck(:id, :cleared_balance, :uncleared_balance),
        @plan.transactions.order(:id).pluck(:id, :amount, :knowledge, :memo, :payee_id), @plan.payees.order(:id).pluck(:id, :knowledge),
        @category.reload.knowledge, @category.month_categories.pluck(:activity, :credit_activity) ]
    end
end
