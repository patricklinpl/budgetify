require "test_helper"

# Request-level checks for the transaction endpoints (issue #33):
# list/create/bulk-update/show/update/delete, account/category/payee/month
# scoped lists, and the import stub.
class TransactionsApiTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @user = User.create!(email_address: "transactions@example.com", password: "password123")
    @token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    @plan = @user.budgets.create!(name: "Everyday")
    @account = @plan.accounts.create!(name: "Checking", type: "checking")
    @group = @plan.category_groups.create!(name: "Everyday Expenses")
    @groceries = @group.categories.create!(budget: @plan, name: "Groceries")
    @current = Date.current.beginning_of_month
  end

  teardown do
    Rails.cache.clear
  end

  test "unauthenticated requests get a 401 in the error envelope" do
    get "/v1/plans/#{@plan.public_id}/transactions"

    assert_response :unauthorized
    assert_equal "not_authorized", response.parsed_body.fetch("error").fetch("name")
  end

  test "unknown plans get a 404.2 in the error envelope" do
    get "/v1/plans/does-not-exist/transactions", headers: auth_headers

    assert_response :not_found
    assert_equal "404.2", response.parsed_body.fetch("error").fetch("id")
  end

  test "POST creates a transaction with detail and id list" do
    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transaction: { account_id: @account.public_id, date: @current.iso8601, amount: -45000, category_id: @groceries.public_id, payee_name: "Coffee Shop", memo: "beans", cleared: "cleared", approved: true } },
      headers: auth_headers, as: :json

    assert_response :created
    data = response.parsed_body.fetch("data")
    transaction = data.fetch("transaction")
    assert_equal [ transaction.fetch("id") ], data.fetch("transaction_ids")
    assert_equal(-45000, transaction.fetch("amount"))
    assert_equal(-45.0, transaction.fetch("amount_currency"))
    assert_equal "-$45.00", transaction.fetch("amount_formatted")
    assert_equal "Coffee Shop", transaction.fetch("payee_name")
    assert_equal "Groceries", transaction.fetch("category_name")
    assert_equal "Checking", transaction.fetch("account_name")
    assert_equal false, transaction.fetch("deleted")
    assert data.key?("server_knowledge")
  end

  test "transactions update account and category activity" do
    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transaction: { account_id: @account.public_id, date: @current.iso8601, amount: -45000, category_id: @groceries.public_id, cleared: "cleared" } },
      headers: auth_headers, as: :json

    get "/v1/plans/#{@plan.public_id}/accounts/#{@account.public_id}", headers: auth_headers
    account = response.parsed_body.fetch("data").fetch("account")
    assert_equal(-45000, account.fetch("balance"))
    assert_equal(-45000, account.fetch("cleared_balance"))
    assert_equal 0, account.fetch("uncleared_balance")

    get "/v1/plans/#{@plan.public_id}/months", headers: auth_headers
    month = response.parsed_body.fetch("data").fetch("months").find { |m| m.fetch("month") == @current.iso8601 }
    assert_equal(-45000, month.fetch("activity"))
    assert_equal 0, month.fetch("income")
    # Cash overspending is deducted from NEXT month's Ready to Assign;
    # the overspent month's own Ready to Assign is unchanged.
    assert_equal 0, month.fetch("to_be_budgeted")
  end

  test "single POST refuses category activity overflow without writing any part of the transaction" do
    second = @plan.accounts.create!(name: "Savings", type: "savings")
    url = "/v1/plans/#{@plan.public_id}/transactions"
    post url, params: { transaction: { account_id: @account.public_id, date: @current.iso8601, amount: -1, category_id: @groceries.public_id } },
      headers: auth_headers, as: :json
    assert_response :created
    ledger = -> {
      [ @plan.reload.server_knowledge, @plan.accounts.order(:id).pluck(:id, :cleared_balance, :uncleared_balance),
        @plan.transactions.order(:id).pluck(:id, :amount, :knowledge), @plan.payees.order(:id).pluck(:id, :knowledge),
        @groceries.reload.knowledge, @groceries.month_categories.pluck(:activity, :credit_activity) ]
    }
    before = ledger.call
    payload = { account_id: second.public_id, date: @current.iso8601, amount: Account::AMOUNT_RANGE.begin, category_id: @groceries.public_id, payee_name: "No partial payee" }
    post url, params: { transaction: payload }, headers: auth_headers, as: :json

    assert_response :bad_request
    assert_equal "application/json", response.media_type
    assert_equal({ "id" => "400", "name" => "bad_request", "detail" => "The transaction would put monthly category activity outside the supported amount range." }, response.parsed_body.fetch("error"))
    assert_equal before, ledger.call

    post url, params: { transaction: payload.merge(amount: Account::AMOUNT_RANGE.begin + 1) }, headers: auth_headers, as: :json
    assert_response :created
    assert_equal Account::AMOUNT_RANGE.begin, @groceries.month_categories.find_by!(month: @current).activity
    assert_equal Account::AMOUNT_RANGE.begin + 1, second.reload.balance
  end

  test "single POST rolls back earlier split rows when a later category activity overflows" do
    dining = @group.categories.create!(budget: @plan, name: "Dining")
    @groceries.month_categories.create!(month: @current, activity: Account::AMOUNT_RANGE.end)
    url = "/v1/plans/#{@plan.public_id}/transactions"
    ledger = -> {
      [ @plan.reload.server_knowledge, @account.reload.balance, @plan.transactions.count,
        SubTransaction.where(parent_transaction: @plan.transactions).count, dining.reload.knowledge,
        dining.month_categories.count, @groceries.reload.knowledge, @groceries.month_categories.pluck(:activity) ]
    }
    before = ledger.call
    post url, params: { transaction: { account_id: @account.public_id, date: @current.iso8601, amount: 2,
      subtransactions: [ { category_id: dining.public_id, amount: 1 }, { category_id: @groceries.public_id, amount: 1 } ] } }, headers: auth_headers, as: :json

    assert_response :bad_request
    assert_equal "bad_request", response.parsed_body.dig("error", "name")
    assert_equal before, ledger.call
  end

  test "single POST checks credit activity even when net category activity fits" do
    card = @plan.accounts.create!(name: "Card", type: "creditCard")
    month = @groceries.month_categories.create!(month: @current, activity: 0, credit_activity: Account::AMOUNT_RANGE.end)
    original = @plan.reload.server_knowledge
    payload = { account_id: card.public_id, date: @current.iso8601, amount: 1, category_id: @groceries.public_id }
    post "/v1/plans/#{@plan.public_id}/transactions", params: { transaction: payload }, headers: auth_headers, as: :json

    assert_response :bad_request
    assert_equal "bad_request", response.parsed_body.dig("error", "name")
    assert_equal [ 0, Account::AMOUNT_RANGE.end ], [ month.reload.activity, month.credit_activity ]
    assert_equal 0, card.reload.balance
    assert_empty card.transactions
    assert_equal original, @plan.reload.server_knowledge
  end

  test "POST with payee_name resolves or creates the payee" do
    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transaction: { account_id: @account.public_id, date: @current.iso8601, amount: -1000, payee_name: "Corner Store" } },
      headers: auth_headers, as: :json

    assert_response :created
    assert @plan.payees.not_deleted.exists?(name: "Corner Store")
  end

  test "POST rejects future dates with a 400" do
    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transaction: { account_id: @account.public_id, date: 1.month.from_now.to_date.iso8601, amount: -1000 } },
      headers: auth_headers, as: :json

    assert_response :bad_request
    assert_equal "bad_request", response.parsed_body.fetch("error").fetch("name")
  end

  test "split transactions validate sub amounts sum to the parent" do
    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transaction: { account_id: @account.public_id, date: @current.iso8601, amount: -10000, subtransactions: [ { amount: -4000, category_id: @groceries.public_id }, { amount: -5000 } ] } },
      headers: auth_headers, as: :json

    assert_response :bad_request

    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transaction: { account_id: @account.public_id, date: @current.iso8601, amount: -10000, subtransactions: [ { amount: -4000, category_id: @groceries.public_id }, { amount: -6000 } ] } },
      headers: auth_headers, as: :json

    assert_response :created
    transaction = response.parsed_body.fetch("data").fetch("transaction")
    assert_equal "Split", transaction.fetch("category_name")
    assert_equal 2, transaction.fetch("subtransactions").size
  end

  test "transfers auto-create the paired transaction" do
    savings = @plan.accounts.create!(name: "Savings", type: "savings")
    transfer_payee = @plan.payees.create!(name: "Transfer : Savings", transfer_account: savings)

    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transaction: { account_id: @account.public_id, date: @current.iso8601, amount: -200000, payee_id: transfer_payee.public_id } },
      headers: auth_headers, as: :json

    assert_response :created
    transaction = response.parsed_body.fetch("data").fetch("transaction")
    assert_equal savings.public_id, transaction.fetch("transfer_account_id")
    pair_id = transaction.fetch("transfer_transaction_id")
    assert_not_nil pair_id

    get "/v1/plans/#{@plan.public_id}/transactions/#{pair_id}", headers: auth_headers
    pair = response.parsed_body.fetch("data").fetch("transaction")
    assert_equal 200000, pair.fetch("amount")
    assert_equal @account.public_id, pair.fetch("transfer_account_id")

    get "/v1/plans/#{@plan.public_id}/accounts/#{savings.public_id}", headers: auth_headers
    assert_equal 200000, response.parsed_body.fetch("data").fetch("account").fetch("balance")
    get "/v1/plans/#{@plan.public_id}/accounts/#{@account.public_id}", headers: auth_headers
    assert_equal(-200000, response.parsed_body.fetch("data").fetch("account").fetch("balance"))
  end

  test "bulk create reports duplicate import ids without duplicating" do
    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transactions: [
        { account_id: @account.public_id, date: @current.iso8601, amount: -1000, import_id: "bank:1" },
        { account_id: @account.public_id, date: @current.iso8601, amount: -2000, import_id: "bank:1" }
      ] },
      headers: auth_headers, as: :json

    assert_response :created
    # The repeat within the same request is a duplicate, not a new row.
    assert_equal 1, response.parsed_body.fetch("data").fetch("transaction_ids").size
    assert_equal [ "bank:1" ], response.parsed_body.fetch("data").fetch("duplicate_import_ids")

    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transactions: [ { account_id: @account.public_id, date: @current.iso8601, amount: -3000, import_id: "bank:1" } ] },
      headers: auth_headers, as: :json

    assert_response :created
    data = response.parsed_body.fetch("data")
    assert_equal [], data.fetch("transaction_ids")
    assert_equal [ "bank:1" ], data.fetch("duplicate_import_ids")
  end

  test "PUT updates a transaction and reverses old amounts" do
    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transaction: { account_id: @account.public_id, date: @current.iso8601, amount: -45000, category_id: @groceries.public_id } },
      headers: auth_headers, as: :json
    id = response.parsed_body.fetch("data").fetch("transaction").fetch("id")

    put "/v1/plans/#{@plan.public_id}/transactions/#{id}",
      params: { transaction: { amount: -50000, memo: "updated" } },
      headers: auth_headers, as: :json

    assert_response :ok
    transaction = response.parsed_body.fetch("data").fetch("transaction")
    assert_equal(-50000, transaction.fetch("amount"))
    assert_equal "updated", transaction.fetch("memo")

    get "/v1/plans/#{@plan.public_id}/accounts/#{@account.public_id}", headers: auth_headers
    assert_equal(-50000, response.parsed_body.fetch("data").fetch("account").fetch("balance"))
  end

  # [engineering] Moving a transaction between accounts is internal-only
  # (the loan payment editor, #66 LOAN-08): the API ignores account_id on
  # update, exactly as it did before the move existed.
  test "PUT ignores account_id and never moves a transaction" do
    savings = @plan.accounts.create!(name: "Savings", type: "savings")
    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transaction: { account_id: @account.public_id, date: @current.iso8601, amount: -45000, category_id: @groceries.public_id } },
      headers: auth_headers, as: :json
    id = response.parsed_body.fetch("data").fetch("transaction").fetch("id")

    put "/v1/plans/#{@plan.public_id}/transactions/#{id}",
      params: { transaction: { account_id: savings.public_id, memo: "updated" } },
      headers: auth_headers, as: :json

    assert_response :ok
    transaction = response.parsed_body.fetch("data").fetch("transaction")
    assert_equal @account.public_id, transaction.fetch("account_id")

    get "/v1/plans/#{@plan.public_id}/accounts/#{@account.public_id}", headers: auth_headers
    assert_equal(-45000, response.parsed_body.fetch("data").fetch("account").fetch("balance"))
    get "/v1/plans/#{@plan.public_id}/accounts/#{savings.public_id}", headers: auth_headers
    assert_equal 0, response.parsed_body.fetch("data").fetch("account").fetch("balance")
  end

  test "PATCH bulk ignores account_id and never moves a transaction" do
    savings = @plan.accounts.create!(name: "Savings", type: "savings")
    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transactions: [ { account_id: @account.public_id, date: @current.iso8601, amount: -2000 } ] },
      headers: auth_headers, as: :json
    id = response.parsed_body.fetch("data").fetch("transaction_ids").first

    patch "/v1/plans/#{@plan.public_id}/transactions",
      params: { transactions: [ { id: id, account_id: savings.public_id, approved: true } ] },
      headers: auth_headers, as: :json

    assert_response :ok
    transaction = response.parsed_body.fetch("data").fetch("transactions").first
    assert_equal @account.public_id, transaction.fetch("account_id")

    get "/v1/plans/#{@plan.public_id}/accounts/#{@account.public_id}", headers: auth_headers
    assert_equal(-2000, response.parsed_body.fetch("data").fetch("account").fetch("balance"))
    get "/v1/plans/#{@plan.public_id}/accounts/#{savings.public_id}", headers: auth_headers
    assert_equal 0, response.parsed_body.fetch("data").fetch("account").fetch("balance")
  end

  test "PATCH bulk updates by id and import_id" do
    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transactions: [
        { account_id: @account.public_id, date: @current.iso8601, amount: -1000, import_id: "bank:1" },
        { account_id: @account.public_id, date: @current.iso8601, amount: -2000 }
      ] },
      headers: auth_headers, as: :json
    ids = response.parsed_body.fetch("data").fetch("transaction_ids")

    patch "/v1/plans/#{@plan.public_id}/transactions",
      params: { transactions: [
        { import_id: "bank:1", approved: true },
        { id: ids.last, approved: true }
      ] },
      headers: auth_headers, as: :json

    assert_response :ok
    transactions = response.parsed_body.fetch("data").fetch("transactions")
    assert_equal 2, transactions.size
    assert transactions.all? { |t| t.fetch("approved") == true }
  end

  test "DELETE soft deletes the transaction and its pair" do
    savings = @plan.accounts.create!(name: "Savings", type: "savings")
    transfer_payee = @plan.payees.create!(name: "Transfer : Savings", transfer_account: savings)
    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transaction: { account_id: @account.public_id, date: @current.iso8601, amount: -200000, payee_id: transfer_payee.public_id } },
      headers: auth_headers, as: :json
    transaction = response.parsed_body.fetch("data").fetch("transaction")

    delete "/v1/plans/#{@plan.public_id}/transactions/#{transaction.fetch("id")}", headers: auth_headers

    assert_response :ok
    assert_equal true, response.parsed_body.fetch("data").fetch("transaction").fetch("deleted")
    assert response.parsed_body.fetch("data").key?("server_knowledge")

    get "/v1/plans/#{@plan.public_id}/accounts/#{@account.public_id}", headers: auth_headers
    assert_equal 0, response.parsed_body.fetch("data").fetch("account").fetch("balance")
    get "/v1/plans/#{@plan.public_id}/accounts/#{savings.public_id}", headers: auth_headers
    assert_equal 0, response.parsed_body.fetch("data").fetch("account").fetch("balance")

    get "/v1/plans/#{@plan.public_id}/transactions/#{transaction.fetch("transfer_transaction_id")}", headers: auth_headers
    assert_response :not_found
  end

  test "GET transactions filters by since_date, until_date and type" do
    create_transaction(amount: -1000, date: @current, approved: false)
    create_transaction(amount: -2000, date: @current, approved: true, category: @groceries)

    get "/v1/plans/#{@plan.public_id}/transactions", headers: auth_headers, params: { type: "unapproved" }
    assert_equal 1, response.parsed_body.fetch("data").fetch("transactions").size

    get "/v1/plans/#{@plan.public_id}/transactions", headers: auth_headers, params: { type: "uncategorized" }
    assert_equal 1, response.parsed_body.fetch("data").fetch("transactions").size

    get "/v1/plans/#{@plan.public_id}/transactions", headers: auth_headers, params: { since_date: (@current + 1.day).iso8601 }
    assert_equal 0, response.parsed_body.fetch("data").fetch("transactions").size
  end

  test "scoped lists return hybrid transactions with server_knowledge" do
    create_transaction(amount: -1000, date: @current, category: @groceries, payee_name: "Corner Store")
    payee = @plan.payees.not_deleted.find_by(name: "Corner Store")

    get "/v1/plans/#{@plan.public_id}/accounts/#{@account.public_id}/transactions", headers: auth_headers
    assert_response :ok
    rows = response.parsed_body.fetch("data").fetch("transactions")
    assert_equal "transaction", rows.first.fetch("type")
    assert response.parsed_body.fetch("data").key?("server_knowledge")

    get "/v1/plans/#{@plan.public_id}/categories/#{@groceries.public_id}/transactions", headers: auth_headers
    assert_equal 1, response.parsed_body.fetch("data").fetch("transactions").size

    get "/v1/plans/#{@plan.public_id}/payees/#{payee.public_id}/transactions", headers: auth_headers
    assert_equal 1, response.parsed_body.fetch("data").fetch("transactions").size

    get "/v1/plans/#{@plan.public_id}/months/#{@current.iso8601}/transactions", headers: auth_headers
    assert_equal 1, response.parsed_body.fetch("data").fetch("transactions").size
  end

  test "unknown scoped ids get a 404.2" do
    get "/v1/plans/#{@plan.public_id}/accounts/00000000-0000-0000-0000-000000000000/transactions", headers: auth_headers
    assert_response :not_found

    get "/v1/plans/#{@plan.public_id}/transactions/00000000-0000-0000-0000-000000000000", headers: auth_headers
    assert_response :not_found
  end

  test "deprecated import is a no-op on an empty plan, including retries" do
    assert_import_no_op
  end

  test "deprecated import preserves existing transactions and balances on retry" do
    create_transaction(amount: -45000, date: @current)
    assert_import_no_op
  end

  test "deprecated import requires authentication and a known plan" do
    post "/v1/plans/#{@plan.public_id}/transactions/import"
    assert_response :unauthorized
    assert_equal "not_authorized", response.parsed_body.dig("error", "name")

    post "/v1/plans/does-not-exist/transactions/import", headers: auth_headers
    assert_response :not_found
    assert_equal "404.2", response.parsed_body.dig("error", "id")
    assert_equal "resource_not_found", response.parsed_body.dig("error", "name")
  end

  test "GET transactions supports last_knowledge_of_server delta" do
    get "/v1/plans/#{@plan.public_id}/transactions", headers: auth_headers
    knowledge = response.parsed_body.fetch("data").fetch("server_knowledge")

    create_transaction(amount: -1000, date: @current)

    get "/v1/plans/#{@plan.public_id}/transactions", headers: auth_headers, params: { last_knowledge_of_server: knowledge }
    assert_equal 1, response.parsed_body.fetch("data").fetch("transactions").size
  end

  private
    def assert_import_no_op
      knowledge = @plan.reload.server_knowledge
      transactions = @plan.transactions.order(:id).map(&:attributes)
      schedules = @plan.scheduled_transactions.order(:id).map(&:attributes)
      accounts = @plan.accounts.order(:id).map(&:attributes)

      2.times do
        post "/v1/plans/#{@plan.public_id}/transactions/import", headers: auth_headers

        assert_response :ok
        assert_equal({ "transaction_ids" => [], "duplicate_import_ids" => [], "server_knowledge" => knowledge },
          response.parsed_body.fetch("data"))
        assert_equal knowledge, @plan.reload.server_knowledge
        assert_equal transactions, @plan.transactions.order(:id).map(&:attributes)
        assert_equal schedules, @plan.scheduled_transactions.order(:id).map(&:attributes)
        assert_equal accounts, @plan.accounts.order(:id).map(&:attributes)
      end
    end

    def create_transaction(amount:, date:, approved: true, category: nil, payee_name: nil)
      post "/v1/plans/#{@plan.public_id}/transactions",
        params: { transaction: { account_id: @account.public_id, date: date.iso8601, amount: amount, approved: approved, category_id: category&.public_id, payee_name: payee_name } },
        headers: auth_headers, as: :json
      assert_response :created
    end

    def auth_headers
      { "Authorization" => "Bearer #{@token}" }
    end

  test "POST with an existing import_id returns duplicate_import_ids and creates nothing" do
    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transaction: { account_id: @account.public_id, date: Date.current.iso8601, amount: -1200, import_id: "bank:dup-1" } },
      headers: auth_headers, as: :json
    assert_response :created

    assert_no_difference -> { @plan.transactions.count } do
      post "/v1/plans/#{@plan.public_id}/transactions",
        params: { transaction: { account_id: @account.public_id, date: Date.current.iso8601, amount: -1200, import_id: "bank:dup-1" } },
        headers: auth_headers, as: :json
      assert_response :created
    end
    data = response.parsed_body["data"]
    assert_equal [], data["transaction_ids"]
    assert_equal [ "bank:dup-1" ], data["duplicate_import_ids"]
  end

  test "POST with transfer_account_id pairs a mirror transaction in the target account" do
    target = @plan.accounts.create!(name: "Savings", type: "savings")
    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transaction: { account_id: @account.public_id, date: Date.current.iso8601, amount: -25000, transfer_account_id: target.public_id } },
      headers: auth_headers, as: :json
    assert_response :created
    transaction = response.parsed_body.dig("data", "transaction")
    assert_equal target.public_id, transaction["transfer_account_id"]
    assert transaction["transfer_transaction_id"].present?

    get "/v1/plans/#{@plan.public_id}/accounts/#{target.public_id}/transactions", headers: auth_headers
    assert_response :ok
    mirror = response.parsed_body.dig("data", "transactions").first
    assert_equal 25000, mirror["amount"]
    assert_equal @account.public_id, mirror["transfer_account_id"]
  end

  test "GET category transactions includes split subtransactions for that category" do
    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transaction: { account_id: @account.public_id, date: Date.current.iso8601, amount: -80000,
        subtransactions: [ { amount: -30000, category_id: @groceries.public_id }, { amount: -50000 } ] } },
      headers: auth_headers, as: :json
    assert_response :created

    get "/v1/plans/#{@plan.public_id}/categories/#{@groceries.public_id}/transactions", headers: auth_headers
    assert_response :ok
    types = response.parsed_body.dig("data", "transactions").map { |row| row["type"] }
    assert_includes types, "subtransaction"
  end

  test "cash overspending reduces the next month's Ready to Assign" do
    last_month = (@current - 1.month).beginning_of_month
    create_transaction(amount: -45000, date: last_month, approved: true, category: @groceries)

    get "/v1/plans/#{@plan.public_id}/months", headers: auth_headers
    months = response.parsed_body.fetch("data").fetch("months")
    assert_equal 0, months.find { |m| m.fetch("month") == last_month.iso8601 }.fetch("to_be_budgeted")
    assert_equal(-45000, months.find { |m| m.fetch("month") == @current.iso8601 }.fetch("to_be_budgeted"))

    get "/v1/plans/#{@plan.public_id}/months/#{last_month.iso8601}/categories/#{@groceries.public_id}", headers: auth_headers
    assert_equal(-45000, response.parsed_body.fetch("data").fetch("category").fetch("balance")) # visible in the overspent month
    get "/v1/plans/#{@plan.public_id}/months/#{@current.iso8601}/categories/#{@groceries.public_id}", headers: auth_headers
    assert_equal 0, response.parsed_body.fetch("data").fetch("category").fetch("balance") # restarts at zero
  end

  test "positive category balances carry into the next month" do
    last_month = (@current - 1.month).beginning_of_month
    patch "/v1/plans/#{@plan.public_id}/months/#{last_month.iso8601}/categories/#{@groceries.public_id}",
      params: { category: { budgeted: 100000 } },
      headers: auth_headers, as: :json
    assert_response :ok
    create_transaction(amount: -45000, date: last_month, approved: true, category: @groceries)

    get "/v1/plans/#{@plan.public_id}/months/#{@current.iso8601}/categories/#{@groceries.public_id}", headers: auth_headers
    assert_equal 55000, response.parsed_body.fetch("data").fetch("category").fetch("balance")
  end

  test "blended cash and credit overspending deducts only the shortfall beyond card spending from next month's Ready to Assign" do
    credit = @plan.accounts.create!(name: "Visa", type: "creditCard")
    last_month = (@current - 1.month).beginning_of_month
    # Budget 100000 last month, then spend 80000 cash and 70000 credit:
    # shortfall -50000; net card spending (70000) takes it first, so all of
    # it is credit overspending and nothing deducts from this month's
    # Ready to Assign [reference rule, #395].
    patch "/v1/plans/#{@plan.public_id}/months/#{last_month.iso8601}/categories/#{@groceries.public_id}",
      params: { category: { budgeted: 100000 } },
      headers: auth_headers, as: :json
    assert_response :ok
    create_transaction(amount: -80000, date: last_month, approved: true, category: @groceries)
    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transaction: { account_id: credit.public_id, date: last_month.iso8601, amount: -70000, category_id: @groceries.public_id, cleared: "cleared" } },
      headers: auth_headers, as: :json
    assert_response :created

    get "/v1/plans/#{@plan.public_id}/months", headers: auth_headers
    current = response.parsed_body.fetch("data").fetch("months").find { |m| m.fetch("month") == @current.iso8601 }
    assert_equal(-100000, current.fetch("to_be_budgeted")) # -100000 assigned, no cash shortfall

    # Smaller cash share: 20000 cash and 50000 credit against 40000 assigned
    # leaves -30000, all of it within the 50000 of card spending, so it is
    # credit overspending.
    plan2 = @user.budgets.create!(name: "Second")
    account2 = plan2.accounts.create!(name: "Checking", type: "checking")
    credit2 = plan2.accounts.create!(name: "Visa", type: "creditCard")
    group2 = plan2.category_groups.create!(name: "Everyday Expenses")
    groceries2 = group2.categories.create!(budget: plan2, name: "Groceries")
    patch "/v1/plans/#{plan2.public_id}/months/#{last_month.iso8601}/categories/#{groceries2.public_id}",
      params: { category: { budgeted: 40000 } },
      headers: auth_headers, as: :json
    assert_response :ok
    post "/v1/plans/#{plan2.public_id}/transactions",
      params: { transactions: [
        { account_id: account2.public_id, date: last_month.iso8601, amount: -20000, category_id: groceries2.public_id, cleared: "cleared" },
        { account_id: credit2.public_id, date: last_month.iso8601, amount: -50000, category_id: groceries2.public_id, cleared: "cleared" }
      ] },
      headers: auth_headers, as: :json
    assert_response :created

    get "/v1/plans/#{plan2.public_id}/months", headers: auth_headers
    current2 = response.parsed_body.fetch("data").fetch("months").find { |m| m.fetch("month") == @current.iso8601 }
    assert_equal(-40000, current2.fetch("to_be_budgeted")) # -40000 assigned, no cash shortfall
    get "/v1/plans/#{plan2.public_id}/months/#{@current.iso8601}/categories/#{groceries2.public_id}", headers: auth_headers
    assert_equal 0, response.parsed_body.fetch("data").fetch("category").fetch("balance")
  end

  test "credit overspending resets Available without reducing Ready to Assign" do
    credit = @plan.accounts.create!(name: "Visa", type: "creditCard")
    last_month = (@current - 1.month).beginning_of_month
    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transaction: { account_id: credit.public_id, date: last_month.iso8601, amount: -45000, category_id: @groceries.public_id, cleared: "cleared" } },
      headers: auth_headers, as: :json
    assert_response :created

    get "/v1/plans/#{@plan.public_id}/months", headers: auth_headers
    months = response.parsed_body.fetch("data").fetch("months")
    assert_equal 0, months.find { |m| m.fetch("month") == @current.iso8601 }.fetch("to_be_budgeted")

    # The shortfall resets to zero next month and becomes credit-card
    # payment underfunding instead of reducing Ready to Assign.
    get "/v1/plans/#{@plan.public_id}/months/#{@current.iso8601}/categories/#{@groceries.public_id}", headers: auth_headers
    assert_equal 0, response.parsed_body.fetch("data").fetch("category").fetch("balance")
    get "/v1/plans/#{@plan.public_id}/months/#{last_month.iso8601}/categories/#{@groceries.public_id}", headers: auth_headers
    assert_equal(-45000, response.parsed_body.fetch("data").fetch("category").fetch("balance")) # visible in the overspent month
  end

  test "updating a transfer re-syncs the paired transaction and its balance" do
    savings = @plan.accounts.create!(name: "Savings", type: "savings")
    transfer_payee = @plan.payees.create!(name: "Transfer : Savings", transfer_account: savings)
    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transaction: { account_id: @account.public_id, date: @current.iso8601, amount: -200000, payee_id: transfer_payee.public_id } },
      headers: auth_headers, as: :json
    id = response.parsed_body.fetch("data").fetch("transaction").fetch("id")

    put "/v1/plans/#{@plan.public_id}/transactions/#{id}",
      params: { transaction: { amount: -300000 } },
      headers: auth_headers, as: :json
    assert_response :ok

    get "/v1/plans/#{@plan.public_id}/accounts/#{savings.public_id}", headers: auth_headers
    assert_equal 300000, response.parsed_body.fetch("data").fetch("account").fetch("balance")
    get "/v1/plans/#{@plan.public_id}/accounts/#{@account.public_id}", headers: auth_headers
    assert_equal(-300000, response.parsed_body.fetch("data").fetch("account").fetch("balance"))
  end

  test "unlinking a transfer soft-deletes the mirror and reverses its amounts" do
    savings = @plan.accounts.create!(name: "Savings", type: "savings")
    transfer_payee = @plan.payees.create!(name: "Transfer : Savings", transfer_account: savings)
    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transaction: { account_id: @account.public_id, date: @current.iso8601, amount: -200000, payee_id: transfer_payee.public_id } },
      headers: auth_headers, as: :json
    transaction = response.parsed_body.fetch("data").fetch("transaction")

    put "/v1/plans/#{@plan.public_id}/transactions/#{transaction.fetch("id")}",
      params: { transaction: { payee_id: nil } },
      headers: auth_headers, as: :json
    assert_response :ok
    assert_nil response.parsed_body.fetch("data").fetch("transaction").fetch("transfer_account_id")

    get "/v1/plans/#{@plan.public_id}/transactions/#{transaction.fetch("transfer_transaction_id")}", headers: auth_headers
    assert_response :not_found
    get "/v1/plans/#{@plan.public_id}/accounts/#{savings.public_id}", headers: auth_headers
    assert_equal 0, response.parsed_body.fetch("data").fetch("account").fetch("balance")
  end

  test "a failed PUT leaves balances and activity unchanged" do
    create_transaction(amount: -45000, date: @current, approved: true, category: @groceries)
    id = @plan.transactions.not_deleted.first.public_id

    put "/v1/plans/#{@plan.public_id}/transactions/#{id}",
      params: { transaction: { amount: -50000, category_id: "00000000-0000-0000-0000-000000000000" } },
      headers: auth_headers, as: :json
    assert_response :bad_request

    get "/v1/plans/#{@plan.public_id}/accounts/#{@account.public_id}", headers: auth_headers
    assert_equal(-45000, response.parsed_body.fetch("data").fetch("account").fetch("balance"))
    get "/v1/plans/#{@plan.public_id}/transactions/#{id}", headers: auth_headers
    assert_equal(-45000, response.parsed_body.fetch("data").fetch("transaction").fetch("amount"))
  end

  test "PATCH bulk rejects unknown ids and future dates" do
    create_transaction(amount: -1000, date: @current, approved: false)

    patch "/v1/plans/#{@plan.public_id}/transactions",
      params: { transactions: [ { id: "00000000-0000-0000-0000-000000000000", approved: true } ] },
      headers: auth_headers, as: :json
    assert_response :bad_request

    patch "/v1/plans/#{@plan.public_id}/transactions",
      params: { transactions: [ { id: @plan.transactions.not_deleted.first.public_id, date: 1.month.from_now.to_date.iso8601 } ] },
      headers: auth_headers, as: :json
    assert_response :bad_request

    get "/v1/plans/#{@plan.public_id}/transactions/#{@plan.transactions.not_deleted.first.public_id}", headers: auth_headers
    transaction = response.parsed_body.fetch("data").fetch("transaction")
    assert_equal false, transaction.fetch("approved")
    assert_equal @current.iso8601, transaction.fetch("date")
  end

  test "type=uncategorized excludes split parents" do
    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transaction: { account_id: @account.public_id, date: @current.iso8601, amount: -10000,
        subtransactions: [ { amount: -4000, category_id: @groceries.public_id }, { amount: -6000 } ] } },
      headers: auth_headers, as: :json
    assert_response :created

    get "/v1/plans/#{@plan.public_id}/transactions", headers: auth_headers, params: { type: "uncategorized" }
    assert_equal 0, response.parsed_body.fetch("data").fetch("transactions").size

    create_transaction(amount: -1000, date: @current, approved: true)
    get "/v1/plans/#{@plan.public_id}/transactions", headers: auth_headers, params: { type: "uncategorized" }
    assert_equal 1, response.parsed_body.fetch("data").fetch("transactions").size
  end

  test "invalid since_date gets a 400" do
    get "/v1/plans/#{@plan.public_id}/transactions", headers: auth_headers, params: { since_date: "not-a-date" }
    assert_response :bad_request
  end

  test "account and month hybrid lists include split subtransactions" do
    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transaction: { account_id: @account.public_id, date: @current.iso8601, amount: -80000,
        subtransactions: [ { amount: -30000, category_id: @groceries.public_id }, { amount: -50000 } ] } },
      headers: auth_headers, as: :json
    assert_response :created

    get "/v1/plans/#{@plan.public_id}/accounts/#{@account.public_id}/transactions", headers: auth_headers
    assert_includes response.parsed_body.fetch("data").fetch("transactions").map { |row| row.fetch("type") }, "subtransaction"

    get "/v1/plans/#{@plan.public_id}/months/#{@current.iso8601}/transactions", headers: auth_headers
    assert_includes response.parsed_body.fetch("data").fetch("transactions").map { |row| row.fetch("type") }, "subtransaction"
  end

  test "delta requests on hybrid lists surface sub-only changes" do
    get "/v1/plans/#{@plan.public_id}/accounts/#{@account.public_id}/transactions", headers: auth_headers
    knowledge = response.parsed_body.fetch("data").fetch("server_knowledge")

    post "/v1/plans/#{@plan.public_id}/transactions",
      params: { transaction: { account_id: @account.public_id, date: @current.iso8601, amount: -80000,
        subtransactions: [ { amount: -30000, category_id: @groceries.public_id }, { amount: -50000 } ] } },
      headers: auth_headers, as: :json
    assert_response :created

    get "/v1/plans/#{@plan.public_id}/accounts/#{@account.public_id}/transactions", headers: auth_headers, params: { last_knowledge_of_server: knowledge }
    types = response.parsed_body.fetch("data").fetch("transactions").map { |row| row.fetch("type") }
    assert_includes types, "subtransaction"
  end
end
