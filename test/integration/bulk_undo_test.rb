require "test_helper"

# #416 One Undo step per bulk action in the register. Synthetic data only.
# [reference] fixtures/undocumented/register/undo/undo_bulk_delete.json: after
# deleting two selected rows, one Undo brings both back with their flags and
# cleared state. The other bulk actions follow the same rule [inferred].
class BulkUndoTest < ActionDispatch::IntegrationTest
  setup do
    travel_to Time.zone.local(2026, 12, 15, 12)
    @user = User.create!(email_address: "bulk-undo@example.com", password: "password123")
    @token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Bulk undo plan")
    @checking = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 500_000 })
    @savings = Account.open!(budget: @plan, attributes: { "name" => "Savings", "type" => "savings", "balance" => 50_000 })
    @card = Account.open!(budget: @plan, attributes: { "name" => "Visa", "type" => "creditCard", "balance" => 0 })
    group = @plan.category_groups.create!(name: "Needs")
    @groceries = group.categories.create!(budget: @plan, name: "Groceries")
    @fun = group.categories.create!(budget: @plan, name: "Fun")
    @target = @plan.category_groups.create!(name: "Wants").categories.create!(budget: @plan, name: "Target")
    @writer = TransactionWriter.new(@plan)
    @month = Date.current.beginning_of_month
  end

  def add_row(amount, memo, account: @checking, date: Date.current, cleared: "uncleared", flag: nil, lines: nil)
    attrs = { "account_id" => account.public_id, "date" => date.iso8601, "amount" => amount, "category_id" => (lines ? nil : @groceries.public_id), "payee_name" => "Shop #{memo}",
      "memo" => memo, "cleared" => cleared, "flag_color" => flag, "subtransactions" => lines }.compact
    @writer.persist_new!(@writer.build(attrs))
  end

  def split(total, memo, account: @checking, transfer: false, date: Date.current)
    lines = [ { "amount" => total / 2, "category_id" => @groceries.public_id, "memo" => "l1" },
      transfer ? { "amount" => total - total / 2, "transfer_account_id" => @savings.public_id, "memo" => "t" } : { "amount" => total - total / 2, "category_id" => @fun.public_id, "memo" => "l2" } ]
    add_row(total, memo, account: account, lines: lines, date: date)
  end

  def bulk(operation, rows, account: @checking, **params)
    post bulk_users_budget_account_transactions_path(@plan.public_id, account.public_id), params: { operation: operation, transaction_ids: rows.map(&:public_id) }.merge(params)
  end

  def undo_step = post(users_budget_undo_path(@plan.public_id), headers: { "X-Turbo-Request-Id" => "t#{SecureRandom.hex(3)}" })
  def redo_step = post(users_budget_redo_path(@plan.public_id), headers: { "X-Turbo-Request-Id" => "t#{SecureRandom.hex(3)}" })

  # Everything the register and the budget show, read again from the database.
  def state
    Transaction.uncached do
      months = [ @month, @month - 1.month ]
      {
        rows: Transaction.where(budget_id: @plan.id, deleted: false).order(:id).map { |t| t.attributes.except("created_at", "updated_at", "knowledge") },
        lines: SubTransaction.where(transaction_id: Transaction.where(budget_id: @plan.id).select(:id), deleted: false).order(:id).map { |s| s.attributes.except("created_at", "updated_at", "knowledge") },
        balances: @plan.accounts.reload.order(:id).map { |a| [ a.balance, a.cleared_balance, a.uncleared_balance ] },
        activity: months.flat_map { |m| @plan.categories.order(:id).map { |c| MonthCategory.find_by(category_id: c.id, month: m)&.activity.to_i } },
        funding: months.map { |m| CreditCardFunding.new(@plan).payment_activity(@card.id, m) },
        ready_to_assign: months.map { |m| MonthSerializer.summary_as_json(@plan, m)[:to_be_budgeted] }
      }
    end
  end

  def steps = UndoStep.where(budget: @plan).count

  # One action, one step, one Undo back to the exact earlier state, one Redo to
  # the exact state after.
  def assert_one_step(operation, rows, account: @checking, **params)
    before = state
    count = steps
    bulk(operation, rows, account: account, **params)
    assert flash[:alert].blank?, flash[:alert]
    assert_equal count + 1, steps, "#{operation} records one step"
    assert_not_equal before, state
    done = state
    undo_step
    assert_equal before, state, "Undo of #{operation}"
    redo_step
    assert_equal done, state, "Redo of #{operation}"
    assert_equal count + 1, steps
  end

  test "[reference] deleting two flagged rows with different cleared states: one Undo brings both back, one Redo deletes both" do
    a = add_row(-10_000, "a", flag: "red", cleared: "cleared")
    b = add_row(-2_500, "b", flag: "blue")
    before = state
    bulk("delete", [ a, b ])
    assert_equal "2 transactions deleted.", flash[:notice]
    assert_equal [ true, true ], [ a, b ].map { |t| t.reload.deleted }
    done = state
    assert_equal 1, UndoStep.where(budget: @plan, undone: false).count
    undo_step
    assert_equal "Undid deleting the transactions.", flash[:undo_status]
    assert_equal before, state
    assert_equal [ %w[red cleared], %w[blue uncleared] ], [ a, b ].map { |t| t.reload.attributes.values_at("flag_color", "cleared") }
    redo_step
    assert_equal "Redid deleting the transactions.", flash[:undo_status]
    assert_equal done, state
    assert_equal [ true, true ], [ a, b ].map { |t| t.reload.deleted }
  end

  test "[engineering] every bulk action is one step on plain rows in different months and flags" do
    rows = [ add_row(-10_000, "a", flag: "red", cleared: "cleared"), add_row(-2_500, "b", date: Date.current - 40.days), add_row(4_000, "c", date: Date.current - 3.days, flag: "green") ]
    assert_one_step("memo", rows, memo: "changed")
    assert_one_step("clear", rows)
    assert_one_step("flag:purple", rows)
    assert_one_step("categorize", rows, category_id: @target.public_id)
    assert_one_step("duplicate", rows)
    assert_one_step("delete", rows)
  end

  test "[engineering] every bulk action is one step on split rows, and on a split with a transfer line with its counterpart" do
    rows = [ split(-20_000, "s1"), split(-30_000, "s2", transfer: true), split(-8_000, "s3", transfer: true, date: Date.current - 40.days) ]
    assert_one_step("memo", rows, memo: "changed")
    assert_one_step("clear", rows)
    assert_one_step("flag:orange", rows)
    assert_one_step("duplicate", rows)
    assert_one_step("delete", rows)
  end

  test "[engineering] every bulk action is one step on credit card rows, card funding and Ready to Assign included" do
    rows = [ add_row(-12_000, "v1", account: @card), add_row(-3_000, "v2", account: @card, date: Date.current - 40.days, flag: "red") ]
    assert_one_step("memo", rows, account: @card, memo: "changed")
    assert_one_step("clear", rows, account: @card)
    assert_one_step("flag:blue", rows, account: @card)
    assert_one_step("categorize", rows, account: @card, category_id: @target.public_id)
    assert_one_step("duplicate", rows, account: @card)
    assert_one_step("delete", rows, account: @card)
  end

  test "[engineering] two splits that transfer to the same account touch each other's images and still undo and redo exactly" do
    rows = [ split(-20_000, "s1", transfer: true), split(-30_000, "s2", transfer: true) ]
    assert_one_step("duplicate", rows)
    assert_one_step("delete", rows)
  end

  test "[engineering] 25 split rows with several lines are one step and the history is kept" do
    older = add_row(-1_000, "older")
    bulk("memo", [ older ], memo: "x")
    rows = Array.new(25) do |i|
      add_row(-10_000, "s#{i}", lines: [ { "amount" => -2_500, "category_id" => @groceries.public_id }, { "amount" => -2_500, "category_id" => @fun.public_id }, { "amount" => -2_500, "category_id" => @target.public_id }, { "amount" => -2_500, "transfer_account_id" => @savings.public_id } ])
    end
    count = steps
    before = state
    bulk("delete", rows)
    assert_equal "25 transactions deleted.", flash[:notice]
    assert_equal count + 1, steps
    assert_nil flash[:undo_cleared]
    assert_equal 2, UndoStep.where(budget: @plan).count
    undo_step
    assert_equal before, state
  end

  test "[engineering] Categorize where every row already has the category records nothing and keeps the Redo steps" do
    a = add_row(-1_000, "a")
    bulk("memo", [ a ], memo: "x")
    undo_step
    count = steps
    undone = UndoStep.where(budget: @plan, undone: true).count
    bulk("categorize", [ a ], category_id: @groceries.public_id)
    assert_equal "1 transaction categorized as Groceries. 1 already had it.", flash[:notice]
    assert_equal count, steps
    assert_equal undone, UndoStep.where(budget: @plan, undone: true).count
  end

  test "[engineering] a refused row refuses the whole action and records nothing" do
    a = add_row(-1_000, "a")
    reconciled = add_row(-2_000, "b", cleared: "reconciled")
    count = steps
    before = state
    bulk("delete", [ a, reconciled ])
    assert_match "Nothing was changed", flash[:alert]
    assert_equal count, steps
    assert_equal before, state
  end

  test "[engineering] one row changed through the API since: Undo is refused as a whole and nothing is written" do
    a = add_row(-10_000, "a")
    b = add_row(-2_500, "b")
    bulk("memo", [ a, b ], memo: "bulk")
    put "/v1/plans/#{@plan.public_id}/transactions/#{b.public_id}", params: { transaction: { memo: "api" } }, headers: { "Authorization" => "Bearer #{@token}" }, as: :json
    assert_response :success
    changed = state
    undo_step
    assert_equal UndoHistory::STALE, flash[:undo_status] # [engineering] the whole Undo is refused, not only the changed row
    assert_equal changed, state
    assert_equal [ "bulk", "api" ], [ a, b ].map { |t| t.reload.memo }
    assert_equal 1, UndoStep.where(budget: @plan, undone: false).count
  end

  test "[engineering] a bulk step is undone and redone in order with an edit, a move of money and an import" do
    a = add_row(-10_000, "a")
    b = add_row(-2_500, "b", flag: "red")
    states = [ state ]
    patch users_budget_account_transaction_path(@plan.public_id, @checking.public_id, a.public_id),
      params: { transaction: { date: Date.current.iso8601, payee: "Shop a", category_id: @groceries.public_id, memo: "edited", outflow: "11.00", inflow: "" } }
    states << state
    patch assign_users_budget_category_path(@plan.public_id, @fun.public_id), params: { assigned: { amount: "5" } }
    states << state
    bulk("delete", [ a, b ])
    states << state
    csv = "Date,Payee,Memo,Outflow,Inflow\n#{Date.current.iso8601},Store,thing,5.00,\n"
    file = Rack::Test::UploadedFile.new(StringIO.new(csv), "text/csv", original_filename: "bank.csv")
    post users_budget_account_import_preview_path(@plan.public_id, @checking.public_id), params: { file: file, date_format: "iso" }, headers: { "Accept" => "text/vnd.turbo-stream.html, text/html" }
    draft = css_select("form.import-confirm input[name=draft]").first["value"]
    digest = css_select("form.import-confirm input[name=digest]").first["value"]
    post users_budget_account_import_confirm_path(@plan.public_id, @checking.public_id), params: { draft: draft, digest: digest }
    states << state
    assert_equal 4, UndoStep.where(budget: @plan).count
    3.times { |i| undo_step; assert_equal states[3 - i], state }
    redo_step
    assert_equal states[2], state
    redo_step
    assert_equal states[3], state
    redo_step
    assert_equal states[4], state
    undo_step
    assert_equal states[3], state
  end

  test "[engineering] a bulk action on 20 rows needs no more queries than before one step per action" do
    rows = Array.new(20) { |i| add_row(-1_000 - i, "m#{i}") }
    count = 0
    counter = ->(*, payload) { count += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:cached] }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { bulk("memo", rows, memo: "q") }
    assert_equal 1, UndoStep.where(budget: @plan).count
    assert_operator count, :<=, 1_532, "query count of a bulk memo on 20 rows: #{count}" # 1,532 before one step per action; it was 1,340 after
  end

  test "[engineering] the new Undo kinds read as an action in the Undo notice" do
    labels = %w[bulk_memo bulk_clear bulk_flag bulk_categorize bulk_duplicate bulk_delete].map { |k| UndoHistory.new(budget: @plan, user: @user, session_key: nil, token: nil).send(:label, UndoStep.new(kind: k)) }
    assert_equal [ "changing the memos", "clearing the transactions", "changing the flags", "categorizing the transactions", "duplicating the transactions", "deleting the transactions" ], labels
  end

  test "[engineering] a group of two loan payments is one step with the loan month images, and Undo and Redo restore the figures" do
    loan = Account.open!(budget: @plan, attributes: { "name" => "Auto Loan", "type" => "autoLoan", "balance" => -500_000, "interest_rate" => 5 })
    history = UndoHistory.new(user: @user, budget: @plan, session_key: "model", token: "loan")
    writer = TransactionWriter.new(@plan, history: history)
    before = state
    Transaction.transaction do
      writer.group!("bulk_duplicate", []) do
        2.times { |i| writer.persist_new!(writer.build("account_id" => @checking.public_id, "date" => (Date.current - i).iso8601, "amount" => -50_000, "payee_id" => loan.transfer_payee.public_id, "cleared" => "cleared")) }
      end
    end
    assert_equal 1, UndoStep.where(budget: @plan).count
    assert UndoStep.last.before.key?(LoanStep::KEY), "the step holds the loan month image"
    done = state
    history.undo!
    assert_equal before, state
    history.redo!
    assert_equal done, state
  end
end
