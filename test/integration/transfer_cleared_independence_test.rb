require "test_helper"
require_relative "../test_helpers/ledger_invariants"

# #496: paired rows in different accounts have independent cleared states.
# Reference: fixtures/undocumented/loans/payment/record_payment_from_checking.json.
# Refusing a financial change to the other account's reconciliation is [engineering].
class TransferClearedIndependenceTest < ActionDispatch::IntegrationTest
  include LedgerInvariants

  setup do
    @user = User.create!(email_address: "cleared496@example.test", password: "password123")
    @plan = PlanLifecycle.create_plan(@user, name: "Transfer state")
    @source = @plan.accounts.create!(name: "Checking", type: "checking")
    @target = @plan.accounts.create!(name: "Savings", type: "savings")
    @category = @plan.category_groups.create!(name: "Test").categories.create!(budget: @plan, name: "Other")
    @date = Date.current - 3.days
    @history = UndoHistory.new(user: @user, budget: @plan, session_key: "register", token: "transfer-state")
  end

  test "memo edits keep each ordinary side's state through Undo and Redo" do
    row = transfer
    pair = row.transfer_transaction
    clear(pair, "reconciled")

    update row, "memo" => "New memo"
    [ nil, :undo!, :redo! ].each do |action|
      @history.public_send(action) if action
      assert_equal [ "cleared", "reconciled" ], [ row.reload.cleared, pair.reload.cleared ]
      assert_equal(action == :undo! ? "Original" : "New memo", pair.memo)
      assert_ledger_consistent @plan
    end

    update pair, "cleared" => "uncleared"
    assert_equal [ "cleared", "uncleared" ], [ row.reload.cleared, pair.reload.cleared ]
    assert_ledger_consistent @plan
  end

  test "a split line counterpart keeps its state through an in-place or rebuilt edit" do
    split = split_transfer
    pair = @target.transactions.not_deleted.sole
    clear(pair, "reconciled")
    update split, "memo" => "Edited parent"
    assert_equal "reconciled", pair.reload.cleared

    update split, { "subtransactions" => split_lines(-30_000, memo: "Edited line") }, rebuild: true
    [ nil, :undo!, :redo! ].each do |action|
      @history.public_send(action) if action
      assert_equal "reconciled", pair.reload.cleared
      assert_equal(action == :undo! ? "Edited parent" : "Edited line", pair.memo)
      assert_equal pair.id, split.reload.sub_transactions.not_deleted.find_by!(transfer_account: @target).transfer_transaction_id
      assert_ledger_consistent @plan
    end
  end

  test "an ordinary edit cannot change the date or amount of a reconciled counterpart" do
    row = transfer
    clear(row.transfer_transaction, "reconciled")
    assert_refused(row, "date" => (@date + 1.day).iso8601)
    assert_refused(row, "amount" => -45_000)
  end

  test "the ordinary register editor says nothing was changed only once on a refused transfer edit" do
    row = transfer
    pair = row.transfer_transaction
    clear(pair, "reconciled")
    sign_in_as(@user)
    knowledge = @plan.reload.server_knowledge
    figures = ledger_figures(@plan)

    patch users_budget_account_transaction_path(@plan.public_id, @source.public_id, row.public_id), params: {
      transaction: { date: @date.iso8601, payee: @target.transfer_payee.name, memo: "Original", outflow: "41.00" }
    }
    assert_response :unprocessable_entity
    assert_select ".plan-settings__errors[role=alert]", count: 1 do |alerts|
      assert_match "Savings is reconciled", alerts.first.text
      assert_equal 1, alerts.first.text.scan(/nothing was changed\./i).size
    end
    assert_select "input[name='transaction[outflow]'][value='41.00']"
    assert_equal [ -40_000, 40_000 ], [ row.reload.amount, pair.reload.amount ]
    assert_equal knowledge, @plan.reload.server_knowledge
    assert_same_figures figures, ledger_figures(@plan), "refused register edit"
  end

  test "the split register editor says nothing was changed only once on a refused transfer edit" do
    split = split_transfer
    clear(@target.transactions.not_deleted.sole, "reconciled")
    sign_in_as(@user)
    knowledge = @plan.reload.server_knowledge
    figures = ledger_figures(@plan)

    patch users_budget_account_transaction_split_path(@plan.public_id, @source.public_id, split.public_id), params: {
      split_action: "save",
      split: { outflow: "55.00", rows: {
        "0" => { payee: @target.transfer_payee.name, outflow: "35.00" },
        "1" => { category_id: @category.public_id, outflow: "20.00" }
      } }
    }
    assert_response :unprocessable_entity
    assert_select ".plan-settings__errors[role=alert]", count: 1 do |alerts|
      assert_match "Savings is reconciled", alerts.first.text
      assert_equal 1, alerts.first.text.scan(/nothing was changed\./i).size
    end
    assert_select "input[name='split[outflow]'][value='55.00']"
    assert_equal knowledge, @plan.reload.server_knowledge
    assert_same_figures figures, ledger_figures(@plan), "refused split edit"
  end

  test "the register editor adds one reassurance for a field-only refusal" do
    sign_in_as(@user)
    assert_no_difference -> { @source.transactions.count } do
      post users_budget_account_transactions_path(@plan.public_id, @source.public_id), params: {
        transaction: { date: @date.iso8601, outflow: "invalid" }
      }
    end
    assert_response :unprocessable_entity
    assert_select ".plan-settings__errors[role=alert]", text: "Nothing was changed.", count: 1
    assert_select "#transaction_outflow-err[role=alert]", text: /\S/
  end

  test "a split edit cannot change the date or amount of a reconciled counterpart" do
    split = split_transfer
    clear(@target.transactions.not_deleted.sole, "reconciled")
    assert_refused(split, "date" => (@date + 1.day).iso8601)
    assert_refused(split, { "amount" => -55_000, "subtransactions" => split_lines(-35_000) }, rebuild: true)
  end

  test "an amount edit preserves the other side's uncleared state when the side isn't reconciled" do
    row = transfer
    pair = row.transfer_transaction
    clear(pair, "uncleared")
    update row, "amount" => -41_000
    assert_equal [ 41_000, "uncleared" ], [ pair.reload.amount, pair.cleared ]
    assert_equal [ 41_000, 0, 41_000 ], [ @target.reload.balance, @target.cleared_balance, @target.uncleared_balance ]
    assert_ledger_consistent @plan
  end

  test "v1 refuses an unconfirmed change to the reconciled side but allows a memo edit" do
    row = transfer
    pair = row.transfer_transaction
    clear(pair, "reconciled")
    token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    headers = { "Authorization" => "Bearer #{token}" }
    path = "/v1/plans/#{@plan.public_id}/transactions"
    figures = ledger_figures(@plan)
    knowledge = @plan.reload.server_knowledge

    put "#{path}/#{row.public_id}", params: { transaction: { amount: -41_000 } }, headers: headers, as: :json
    assert_response :bad_request
    assert_equal "400", response.parsed_body.dig("error", "id")
    assert_match(/Savings is reconciled/, response.parsed_body.dig("error", "detail"))
    assert_equal knowledge, @plan.reload.server_knowledge
    assert_same_figures figures, ledger_figures(@plan), "refused v1 PUT"

    patch path, params: { transactions: [ { id: row.public_id, date: (@date + 1.day).iso8601 } ] }, headers: headers, as: :json
    assert_response :bad_request
    assert_equal knowledge, @plan.reload.server_knowledge
    assert_same_figures figures, ledger_figures(@plan), "refused v1 PATCH"

    put "#{path}/#{row.public_id}", params: { transaction: { memo: "API memo" } }, headers: headers, as: :json
    assert_response :ok
    assert_equal [ "API memo", "reconciled" ], [ pair.reload.memo, pair.cleared ]
    assert_ledger_consistent @plan
  end

  test "rebuilt split lines keep separate reconciled counterparts when reordered" do
    first = { "payee_id" => @target.transfer_payee.public_id, "amount" => -30_000, "memo" => "First" }
    second = { "payee_id" => @target.transfer_payee.public_id, "amount" => -10_000, "memo" => "Second" }
    split = create("payee_name" => "Mixed", "subtransactions" => [ first, second ])
    pairs = @target.transactions.not_deleted.order(:id)
    clear(pairs.first, "reconciled")
    clear(pairs.last, "uncleared")
    expected = pairs.pluck(:id, :amount, :cleared, :memo)

    update split, { "subtransactions" => [ second, first ] }, rebuild: true
    assert_equal expected, pairs.pluck(:id, :amount, :cleared, :memo)
    assert_ledger_consistent @plan
  end

  private
    def create(attributes)
      writer = TransactionWriter.new(@plan)
      Transaction.transaction do
        writer.persist_new!(writer.build({ "account_id" => @source.public_id,
          "date" => @date.iso8601, "amount" => -40_000, "cleared" => "cleared", "memo" => "Original" }.merge(attributes)))
      end
    end

    def transfer = create("transfer_account_id" => @target.public_id)

    def split_transfer
      create("amount" => -50_000, "payee_name" => "Mixed", "subtransactions" => split_lines(-30_000))
    end

    def split_lines(transfer_amount, memo: nil)
      [ { "payee_id" => @target.transfer_payee.public_id, "amount" => transfer_amount, "memo" => memo },
        { "category_id" => @category.public_id, "amount" => -20_000 } ]
    end

    def clear(row, state)
      Transaction.transaction { TransactionWriter.new(@plan).set_cleared!(row, state) }
    end

    def update(row, attributes = nil, rebuild: false, **fields)
      Transaction.transaction do
        TransactionWriter.new(@plan, history: @history).update!(row.reload, attributes || fields, rebuild_subs: rebuild)
      end
    end

    def assert_refused(row, attributes = nil, rebuild: false, **fields)
      figures = ledger_figures(@plan)
      steps = @history.steps.count
      knowledge = @plan.reload.server_knowledge
      error = assert_raises(TransactionWriter::Invalid) { update(row, attributes || fields, rebuild: rebuild) }
      assert_match(/is reconciled.*Nothing was changed/i, error.message)
      assert_same_figures figures, ledger_figures(@plan), "refused edit"
      assert_equal steps, @history.steps.count
      assert_equal knowledge, @plan.reload.server_knowledge
      assert_ledger_consistent @plan
    end
    end
