require "test_helper"

class BulkCreateAllOrNothingTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    user = users(:one)
    token = user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    @headers = { "Authorization" => "Bearer #{token}" }
    @plan = PlanLifecycle.create_plan(user, name: "Bulk creation")
    account = @plan.accounts.create!(name: "Checking", type: "checking")
    @entries = %w[first second third].map do |memo|
      { account_id: account.public_id, date: Date.current.iso8601, amount: -100, memo: memo }
    end
  end

  teardown { Rails.cache.clear }

  [ 2, 3 ].each do |position|
    test "unknown category at position #{position} rolls back the batch" do
      assert_atomic_retry(position, category_id: SecureRandom.uuid)
    end

    test "future date at position #{position} rolls back the batch" do
      assert_atomic_retry(position, date: Date.tomorrow.iso8601)
    end

    test "unbalanced split at position #{position} rolls back the batch" do
      assert_atomic_retry(position, subtransactions: [ { amount: -50 }, { amount: -60 } ])
    end
  end

  test "duplicate imports are skipped while valid entries commit" do
    imported = @entries.first.merge(import_id: "import-483")
    create_batch([ imported, imported, @entries.last ])
    assert_response :created
    data = response.parsed_body.fetch("data")
    assert_equal [ "import-483" ], data.fetch("duplicate_import_ids")
    assert_equal %w[first third], data.fetch("transactions").pluck("memo")
    assert_equal @plan.transactions.order(:id).pluck(:public_id), data.fetch("transaction_ids")
  end

  private
    def create_batch(entries)
      post "/v1/plans/#{@plan.public_id}/transactions", params: { transactions: entries }, headers: @headers, as: :json
    end

    def balances
      @plan.accounts.order(:id).pluck(:balance, :cleared_balance, :uncleared_balance)
    end

    def assert_atomic_retry(position, changes)
      entries = @entries.dup
      entries[position - 1] = entries[position - 1].merge(changes)
      knowledge = @plan.reload.server_knowledge
      before = balances
      create_batch(entries)
      assert_response :bad_request
      assert_equal "bad_request", response.parsed_body.dig("error", "name")
      assert_empty @plan.transactions
      assert_equal knowledge, @plan.reload.server_knowledge
      assert_equal before, balances

      create_batch(@entries)
      assert_response :created
      assert_equal %w[first second third], @plan.transactions.order(:id).pluck(:memo)
    end
end
