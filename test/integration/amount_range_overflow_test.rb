require "test_helper"

# #442 Every write that would put a stored total (an account balance, its
# cleared or uncleared part, or a month's category activity) outside the
# signed 64-bit range is refused by the one shared check, AmountRange.check!,
# with a normal 4xx error or a form message, and writes nothing. The adjacent
# value at each boundary still saves. All data here is synthetic.
class AmountRangeOverflowTest < ActionDispatch::IntegrationTest
  MIN = AmountRange::RANGE.begin
  MAX = AmountRange::RANGE.end
  ACCOUNT_REFUSAL = { "id" => "400", "name" => "bad_request", "detail" => AmountRange::ACCOUNT_BALANCE }.freeze
  CATEGORY_REFUSAL = { "id" => "400", "name" => "bad_request", "detail" => AmountRange::CATEGORY_ACTIVITY }.freeze

  setup do
    Rails.cache.clear
    @user = users(:one)
    sign_in_as(@user)
    token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    @headers = { "Authorization" => "Bearer #{token}" }
    @plan = PlanLifecycle.create_plan(@user, name: "Synthetic range plan")
    @checking = @plan.accounts.create!(name: "Synthetic Checking", type: "checking")
    @savings = @plan.accounts.create!(name: "Synthetic Savings", type: "savings")
    group = @plan.category_groups.create!(name: "Synthetic Expenses")
    @groceries = group.categories.create!(budget: @plan, name: "Groceries")
    @dining = group.categories.create!(budget: @plan, name: "Dining")
    @month = Date.current.beginning_of_month
    @api = "/v1/plans/#{@plan.public_id}"
    @register = users_budget_account_transactions_path(@plan.public_id, @checking.public_id)
  end

  teardown { Rails.cache.clear }

  test "the shared check covers both ends of the range and nothing past them" do
    assert_nil AmountRange.check!(MIN, MAX, 0, message: "unused")
    [ MIN - 1, MAX + 1 ].each do |total|
      error = assert_raises(TransactionWriter::OutOfRange) { AmountRange.check!(0, total, message: "Out of range.") }
      assert_equal "Out of range.", error.message
      assert_kind_of TransactionWriter::Invalid, error
    end
    assert_same AmountRange::RANGE, Account::AMOUNT_RANGE
  end

  # POST /transactions (single)

  test "single POST refuses an account balance overflow, writes nothing, and takes the adjacent amount" do
    seed_row(@checking, MIN + 1, @dining)
    before = ledger
    post_transaction(row(@checking, -2, @groceries).merge(payee_name: "No partial payee"))
    assert_refused ACCOUNT_REFUSAL
    assert_equal before, ledger

    post_transaction(row(@checking, -1, @groceries))
    assert_response :created
    assert_equal [ MIN, MIN + 1, -1 ], balances(@checking)
  end

  test "single POST checks the cleared and uncleared parts of a balance separately" do
    seed_row(@checking, MIN, @dining)
    seed_row(@checking, 5, @dining, cleared: "uncleared")
    before = ledger
    post_transaction(row(@checking, -1, @groceries).merge(cleared: "cleared"))
    assert_refused ACCOUNT_REFUSAL
    assert_equal before, ledger

    post_transaction(row(@checking, -1, @groceries).merge(cleared: "uncleared"))
    assert_response :created
    assert_equal [ MIN + 4, MIN, 4 ], balances(@checking)
  end

  test "single POST refuses a transfer whose other account would overflow" do
    seed_row(@savings, MAX, @dining)
    before = ledger
    post_transaction({ account_id: @checking.public_id, date: Date.current.iso8601, amount: -1, payee_id: @savings.transfer_payee.public_id })
    assert_refused ACCOUNT_REFUSAL
    assert_equal before, ledger
  end

  # POST /transactions (bulk)

  test "bulk POST rolls back earlier entries when a later one overflows an account balance" do
    seed_row(@savings, MIN, @dining)
    before = ledger
    entries = [ row(@checking, -1_000, @groceries).merge(memo: "Written first"), row(@savings, -1, @groceries) ]
    post "#{@api}/transactions", params: { transactions: entries }, headers: @headers, as: :json
    assert_refused ACCOUNT_REFUSAL
    assert_equal before, ledger

    entries.last[:amount] = 1
    post "#{@api}/transactions", params: { transactions: entries }, headers: @headers, as: :json
    assert_response :created
    assert_equal 2, response.parsed_body.dig("data", "transaction_ids").size
  end

  test "bulk POST rolls back earlier entries when a later one overflows category activity" do
    @groceries.month_categories.create!(month: @month, activity: MIN)
    before = ledger
    entries = [ row(@checking, -1_000, @dining), row(@savings, -1, @groceries) ]
    post "#{@api}/transactions", params: { transactions: entries }, headers: @headers, as: :json
    assert_refused CATEGORY_REFUSAL
    assert_equal before, ledger
  end

  test "bulk POST keeps its earlier answer for other refused entries" do
    entries = [ row(@checking, -1_000, @groceries).merge(memo: "Kept"), row(@checking, -1, @groceries).merge(date: Date.current.next_day.iso8601) ]
    post "#{@api}/transactions", params: { transactions: entries }, headers: @headers, as: :json
    assert_response :bad_request
    assert_equal TransactionWriter::FUTURE_DATE, response.parsed_body.dig("error", "detail")
    assert_equal [ "Kept" ], @plan.transactions.pluck(:memo)
  end

  # PUT /transactions/:id and PATCH /transactions

  test "PUT refuses an account balance overflow and writes nothing" do
    seed_row(@checking, MIN + 1, @dining)
    id = seed_row(@checking, 0, @groceries).public_id
    before = ledger
    put "#{@api}/transactions/#{id}", params: { transaction: { amount: -2, memo: "Not written" } }, headers: @headers, as: :json
    assert_refused ACCOUNT_REFUSAL
    assert_equal before, ledger

    put "#{@api}/transactions/#{id}", params: { transaction: { amount: -1 } }, headers: @headers, as: :json
    assert_response :ok
    assert_equal MIN, @checking.reload.balance
  end

  test "PATCH rolls back an earlier edit when a later one overflows an account balance" do
    first = seed_row(@savings, -5, @groceries).public_id
    seed_row(@checking, MIN + 1, @dining)
    last = seed_row(@checking, 0, @groceries).public_id
    before = ledger
    entries = [ { id: first, memo: "Edited first", payee_name: "New payee" }, { id: last, amount: -2 } ]
    patch "#{@api}/transactions", params: { transactions: entries }, headers: @headers, as: :json
    assert_refused ACCOUNT_REFUSAL
    assert_equal before, ledger
  end

  test "DELETE refuses a reversal that would overflow an account balance" do
    seed_row(@checking, MIN, @dining)
    big = seed_row(@checking, MAX, @groceries)
    seed_row(@checking, -MAX, @groceries)
    before = ledger
    delete "#{@api}/transactions/#{big.public_id}", headers: @headers, as: :json
    assert_refused ACCOUNT_REFUSAL
    assert_equal before, ledger
  end

  # PATCH /accounts/:id balance

  test "account balance PATCH refuses a Ready to Assign activity overflow and writes nothing" do
    inflow = @plan.categories.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
    inflow.month_categories.find_or_create_by!(month: @month).update!(activity: MAX - 4)
    before = ledger + [ @checking.reload.name, inflow.month_categories.pluck(:activity) ]
    patch "#{@api}/accounts/#{@checking.public_id}", params: { account: { name: "Not renamed", balance: 5 } }, headers: @headers, as: :json
    assert_response :unprocessable_entity
    assert_equal "application/json", response.media_type
    assert_equal({ "id" => "422", "name" => "unprocessable_entity", "detail" => AmountRange::CATEGORY_ACTIVITY }, response.parsed_body.fetch("error"))
    assert_equal before, ledger + [ @checking.reload.name, inflow.month_categories.pluck(:activity) ]

    patch "#{@api}/accounts/#{@checking.public_id}", params: { account: { balance: 4 } }, headers: @headers, as: :json
    assert_response :ok
    assert_equal MAX, inflow.month_categories.find_by!(month: @month).activity
  end

  # Browser forms

  test "the Add Transaction form shows the refusal instead of an error page" do
    seed_row(@checking, MIN + 1_000, @dining)
    before = ledger
    post @register, params: { transaction: form(outflow: "5.00") }
    assert_response :unprocessable_entity
    assert_select ".plan-settings__errors[role=alert] p", text: AmountRange::ACCOUNT_BALANCE
    assert_select "input[name='transaction[outflow]'][value='5.00']"
    assert_equal before, ledger
  end

  test "the Edit Transaction form shows the refusal instead of an error page" do
    seed_row(@checking, MIN + 1_000, @dining)
    edited = seed_row(@checking, 0, @groceries)
    before = ledger
    patch users_budget_account_transaction_path(@plan.public_id, @checking.public_id, edited.public_id), params: { transaction: form(outflow: "5.00") }
    assert_response :unprocessable_entity
    assert_select ".plan-settings__errors[role=alert] p", text: AmountRange::ACCOUNT_BALANCE
    assert_equal before, ledger
  end

  test "the split form shows a category activity refusal instead of an error page" do
    @groceries.month_categories.create!(month: @month, activity: MIN + 1_000)
    before = ledger
    lines = { "0" => { category_id: @dining.public_id, outflow: "1.00" }, "1" => { category_id: @groceries.public_id, outflow: "2.00" } }
    post "#{@register}/new-posted-split", params: { transaction: form(category_id: "split").except(:outflow, :inflow), split_action: "save", split: { outflow: "3.00", rows: lines } }
    assert_response :unprocessable_entity
    assert_select "[role=alert]", text: /#{Regexp.escape(AmountRange::CATEGORY_ACTIVITY)}/
    assert_equal before, ledger
  end

  test "the account balance form shows a Ready to Assign activity refusal instead of an error page" do
    inflow = @plan.categories.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
    inflow.month_categories.find_or_create_by!(month: @month).update!(activity: MAX - 1_000)
    before = ledger
    post adjust_users_budget_account_path(@plan.public_id, @checking.public_id), params: { adjustment: { balance: "5.00" }, shown_balance: 0 }
    assert_response :unprocessable_entity
    assert_select ".plan-settings__errors", text: /#{Regexp.escape(AmountRange::CATEGORY_ACTIVITY)}/
    assert_equal before, ledger
  end

  test "the reconcile form shows a refusal instead of an error page" do
    seed_row(@checking, MIN + 1_000, @dining)
    before = ledger
    post users_budget_account_reconciliation_path(@plan.public_id, @checking.public_id),
      params: { answer: "no", step: "finish", balance: "5.00", reconciled_stamp: @checking.reload.reconciled_stamp }
    assert_response :unprocessable_entity
    assert_match Account::ADJUSTMENT_TOO_LARGE, response.body
    assert_equal before, ledger
  end

  private
    def row(account, amount, category)
      { account_id: account.public_id, date: Date.current.iso8601, amount: amount, category_id: category.public_id }
    end

    def form(**fields)
      { date: Date.current.iso8601, payee: "Synthetic Payee", category_id: @groceries.public_id, memo: "", outflow: "", inflow: "" }.merge(fields)
    end

    def post_transaction(attributes)
      post "#{@api}/transactions", params: { transaction: attributes }, headers: @headers, as: :json
    end

    def seed_row(account, amount, category, cleared: "cleared")
      TransactionWriter.new(@plan).persist_new!(@plan.transactions.new(account: account, category: category, date: Date.current, amount: amount, cleared: cleared, approved: true))
    end

    def balances(account)
      account.reload.then { |a| [ a.balance, a.cleared_balance, a.uncleared_balance ] }
    end

    def assert_refused(error)
      assert_response :bad_request
      assert_equal "application/json", response.media_type
      assert_equal error, response.parsed_body.fetch("error")
    end

    # Everything a refused write could have touched.
    def ledger
      [ @plan.reload.server_knowledge,
        @plan.accounts.order(:id).pluck(:id, :balance, :cleared_balance, :uncleared_balance),
        @plan.transactions.order(:id).pluck(:id, :amount, :deleted, :memo, :cleared, :payee_id, :knowledge),
        SubTransaction.where(parent_transaction: @plan.transactions).order(:id).pluck(:id, :amount, :category_id),
        @plan.payees.order(:id).pluck(:id, :name, :knowledge),
        MonthCategory.where(category: @plan.categories).order(:id).pluck(:id, :activity, :credit_activity) ]
    end
end
