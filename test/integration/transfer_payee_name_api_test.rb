require "test_helper"

# #483 A payee_name never makes, keeps-by-accident or breaks a transfer: a name
# that is another account's transfer payee is refused, the row's own transfer
# payee name is no change, and the row opposite a split cannot be unlinked by
# its payee.
class TransferPayeeNameApiTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @user = User.create!(email_address: "transfer-payee-name@example.com", password: "password123")
    @token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    @plan = @user.budgets.create!(name: "Everyday")
    @checking = @plan.accounts.create!(name: "Checking", type: "checking")
    @savings = @plan.accounts.create!(name: "Savings", type: "savings")
    @house = @plan.accounts.create!(name: "House", type: "otherAsset", on_budget: false)
    @loan = @plan.accounts.create!(name: "Car", type: "autoLoan")
    @groceries = @plan.category_groups.create!(name: "Everyday").categories.create!(budget: @plan, name: "Groceries")
  end

  teardown { Rails.cache.clear }

  def headers = { "Authorization" => "Bearer #{@token}" }
  def base = "/v1/plans/#{@plan.public_id}/transactions"
  def today = Date.current.iso8601

  def tx(body) = { transaction: { account_id: @checking.public_id, date: today, amount: -10_000 }.merge(body) }

  def assert_refused(detail_match)
    assert_response :bad_request
    assert_equal "bad_request", response.parsed_body.dig("error", "name")
    assert_match detail_match, response.parsed_body.dig("error", "detail")
  end

  def snapshot = [ Transaction.count, Payee.count, @plan.reload.server_knowledge, @checking.reload.balance, @savings.reload.balance ]

  NAMES = [ "Transfer : Savings", "transfer : savings", "  Transfer : Savings " ].freeze

  test "POST refuses a transfer payee name, with and without import_id, and writes nothing" do
    NAMES.each_with_index do |name, i|
      before = snapshot
      post base, params: tx(payee_name: name, import_id: (i.odd? ? "YNAB:-10000:#{today}:#{i}" : nil)), headers: headers, as: :json
      assert_refused(/payee name cannot make a transfer/)
      assert_equal before, snapshot
    end
  end

  test "bulk POST refuses a transfer payee name" do
    post base, params: { transactions: [ tx(payee_name: "Grocer")[:transaction], tx(payee_name: "Transfer : Savings")[:transaction] ] }, headers: headers, as: :json
    assert_refused(/payee name cannot make a transfer/)
  end

  test "a split line named for a transfer payee is refused" do
    before = snapshot
    post base, params: tx(amount: -30_000, subtransactions: [
      { amount: -20_000, payee_name: "Transfer : Savings" }, { amount: -10_000, category_id: @groceries.public_id }
    ]), headers: headers, as: :json
    assert_refused(/payee name cannot make a transfer/)
    assert_equal before, snapshot
  end

  def create_transfer
    post base, params: tx(transfer_account_id: @savings.public_id), headers: headers, as: :json
    assert_response :created
    response.parsed_body.dig("data", "transaction", "id")
  end

  test "PUT and PATCH refuse another transfer payee name and keep the transfer" do
    id = create_transfer
    before = snapshot
    put "#{base}/#{id}", params: { transaction: { payee_name: "Transfer : Car" } }, headers: headers, as: :json
    assert_refused(/payee name cannot make a transfer/)
    patch base, params: { transactions: [ { id: id, payee_name: "Transfer : Car" } ] }, headers: headers, as: :json
    assert_refused(/payee name cannot make a transfer/)
    assert_equal before, snapshot
  end

  test "PUT with the row's own transfer payee name keeps the counterpart and saves the memo" do
    id = create_transfer
    put "#{base}/#{id}", params: { transaction: { payee_name: "transfer : savings", memo: "kept" } }, headers: headers, as: :json
    assert_response :ok
    assert_equal @savings.public_id, response.parsed_body.dig("data", "transaction", "transfer_account_id")
    assert_equal 1, @savings.transactions.not_deleted.where(memo: "kept").count
  end

  test "an ordinary transfer can still become a regular row by a plain name" do
    id = create_transfer
    put "#{base}/#{id}", params: { transaction: { payee_name: "Grocer" } }, headers: headers, as: :json
    assert_response :ok
    assert_nil response.parsed_body.dig("data", "transaction", "transfer_account_id")
  end

  [ [ :house, "Transfer : House" ], [ :loan, "Transfer : Car" ] ].each do |kind, own_name|
    test "the row opposite a split to #{kind} cannot be unlinked by its payee" do
      dest = kind == :house ? @house : @loan
      post base, params: tx(amount: -30_000, transfer_account_id: dest.public_id, subtransactions: [
        { amount: -20_000, category_id: @groceries.public_id }, { amount: -10_000, category_id: @groceries.public_id }
      ]), headers: headers, as: :json
      assert_response :created
      split_id = response.parsed_body.dig("data", "transaction", "id")
      pair = dest.transactions.not_deleted.sole
      before = snapshot
      attempts = [ { payee_name: "Transfer : Savings" }, { payee_name: "Grocer" }, { payee_id: nil }, { payee_id: @savings.transfer_payee.public_id }, { payee_name: "Transfer : Checking", payee_id: nil } ]
      attempts.each do |attrs|
        put "#{base}/#{pair.public_id}", params: { transaction: attrs.merge(memo: "x") }, headers: headers, as: :json
        assert_refused(/other side of a split in Checking/) if attrs != { payee_name: "Transfer : Checking", payee_id: nil }
        patch base, params: { transactions: [ { id: pair.public_id }.merge(attrs) ] }, headers: headers, as: :json if attrs[:payee_name] == "Grocer"
        assert_refused(/other side of a split in Checking/) if attrs[:payee_name] == "Grocer"
      end
      assert_equal false, Transaction.find_by(public_id: split_id).deleted
      assert_equal before[1], snapshot[1]

      own = "Transfer : Checking"
      put "#{base}/#{pair.public_id}", params: { transaction: { payee_name: own, memo: "note" } }, headers: headers, as: :json
      assert_response :ok
      assert_equal "note", pair.reload.memo
      assert_equal false, Transaction.find_by(public_id: split_id).deleted
      assert_equal 2, Transaction.find_by(public_id: split_id).sub_transactions.not_deleted.count
    end
  end
end
