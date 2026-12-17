require "test_helper"

# Split-transfer children through the API (#60). A subtransaction whose
# payee_id is an account's transfer payee is a split transfer (spec:
# SaveSubTransaction.payee_id, SubTransaction.transfer_account_id and
# transfer_transaction_id). The counterpart is changed only through its split.
# Schema conformance of these responses is pinned in test/contract.
class SplitTransferApiTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @user = User.create!(email_address: "split-transfer-api@example.com", password: "password123")
    @token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    @plan = @user.budgets.create!(name: "Everyday")
    @savings = @plan.accounts.create!(name: "Savings", type: "savings")
    @cash = @plan.accounts.create!(name: "Cash", type: "cash")
    @card = @plan.accounts.create!(name: "Visa", type: "creditCard")
    @groceries = @plan.category_groups.create!(name: "Everyday").categories.create!(budget: @plan, name: "Groceries")
  end

  teardown { Rails.cache.clear }

  def headers = { "Authorization" => "Bearer #{@token}" }
  def base = "/v1/plans/#{@plan.public_id}/transactions"

  def create_split(transfer_payee: @cash.transfer_payee)
    post base, params: { transaction: { account_id: @savings.public_id, date: Date.current.iso8601, amount: -30_000, payee_name: "Mixed", subtransactions: [
      { amount: -40_000, payee_id: transfer_payee.public_id, memo: "to jar" },
      { amount: 10_000, category_id: @groceries.public_id }
    ] } }, headers: headers, as: :json
  end

  test "POST a split with a transfer child creates the counterpart, and the responses conform to the spec" do
    create_split
    assert_response :created
    detail = response.parsed_body.dig("data", "transaction")
    child = detail.fetch("subtransactions").find { |sub| sub["amount"] == -40_000 }
    assert_equal @cash.public_id, child.fetch("transfer_account_id")
    assert_equal "Transfer : Cash", child.fetch("payee_name")
    assert_nil child.fetch("category_id")
    pair = @cash.transactions.not_deleted.sole
    assert_equal pair.public_id, child.fetch("transfer_transaction_id")
    assert_equal [ 40_000, @savings.id, "to jar" ], [ pair.amount, pair.transfer_account_id, pair.memo ]
    assert_equal(-30_000, @savings.reload.balance)
    assert_equal 40_000, @cash.reload.balance

    get "#{base}/#{pair.public_id}", headers: headers
    assert_response :ok
    assert_equal @savings.public_id, response.parsed_body.dig("data", "transaction", "transfer_account_id")
  end

  test "the counterpart refuses DELETE and amount edits with a 400 error envelope; deleting the split removes it" do
    create_split
    split_id = response.parsed_body.dig("data", "transaction", "id")
    pair = @cash.transactions.not_deleted.sole

    delete "#{base}/#{pair.public_id}", headers: headers
    assert_response :bad_request
    assert_equal "400", response.parsed_body.dig("error", "id")
    assert_match(/other side of a split transfer in Savings/, response.parsed_body.dig("error", "detail"))

    put "#{base}/#{pair.public_id}", params: { transaction: { amount: 1_000 } }, headers: headers, as: :json
    assert_response :bad_request
    assert_equal 40_000, pair.reload.amount

    put "#{base}/#{pair.public_id}", params: { transaction: { memo: "seen", cleared: "cleared" } }, headers: headers, as: :json
    assert_response :ok
    assert_equal "seen", pair.reload.memo

    delete "#{base}/#{split_id}", headers: headers
    assert_response :ok
    assert pair.reload.deleted
    assert_equal 0, @cash.reload.balance
    assert_equal 0, @savings.reload.balance
  end

  test "a transfer child to a credit card is refused with a 400 and nothing is written" do
    create_split(transfer_payee: @card.transfer_payee)
    assert_response :bad_request
    assert_match(/only transfer between two checking, savings or cash accounts/, response.parsed_body.dig("error", "detail"))
    assert_equal 0, @plan.transactions.count
    assert_equal 0, @card.reload.balance
  end

  # #457 [reference] v1 cannot update the lines of an existing split, so the
  # re-split goes through the writer, as the web split editor does.
  test "updating the split's child amount moves the counterpart with it" do
    create_split
    split_id = response.parsed_body.dig("data", "transaction", "id")
    pair_id = @cash.transactions.not_deleted.sole.public_id
    split = @plan.transactions.find_by!(public_id: split_id)
    Transaction.transaction do
      TransactionWriter.new(@plan).update!(split, { "amount" => -25_000, "subtransactions" => [
        { "amount" => -35_000, "payee_id" => @cash.transfer_payee.public_id },
        { "amount" => 10_000, "category_id" => @groceries.public_id }
      ] }, rebuild_subs: true)
    end
    get "#{base}/#{split_id}", headers: headers
    child = response.parsed_body.dig("data", "transaction", "subtransactions").find { |sub| sub["transfer_account_id"] }
    assert_equal pair_id, child.fetch("transfer_transaction_id"), "the counterpart keeps its id across the edit"
    assert_equal [ 35_000 ], @cash.transactions.not_deleted.pluck(:amount)
    assert_equal 35_000, @cash.reload.balance
    assert_equal(-25_000, @savings.reload.balance)
  end
end
