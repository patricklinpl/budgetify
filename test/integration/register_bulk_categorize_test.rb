require "test_helper"

# #416 Categorize for the selected register rows. Synthetic data only.
# [unverified] YNAB's result of applying Categorize (the recording cancels it).
class RegisterBulkCategorizeTest < ActionDispatch::IntegrationTest
  setup do
    travel_to Time.zone.local(2026, 12, 15, 12)
    @user = User.create!(email_address: "categorize@example.com", password: "password123")
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Categorize plan")
    @checking = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 500_000 })
    @savings = Account.open!(budget: @plan, attributes: { "name" => "Savings", "type" => "savings", "balance" => 50_000 })
    @card = Account.open!(budget: @plan, attributes: { "name" => "Visa", "type" => "creditCard", "balance" => 0 })
    @tracking = Account.open!(budget: @plan, attributes: { "name" => "House", "type" => "otherAsset", "balance" => 900_000 })
    @inflow = @plan.categories.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
    group = @plan.category_groups.create!(name: "Needs")
    @groceries = group.categories.create!(budget: @plan, name: "Groceries")
    @fun = group.categories.create!(budget: @plan, name: "Fun")
    @rent = group.categories.create!(budget: @plan, name: "Rent")
    @target = @plan.category_groups.create!(name: "Wants").categories.create!(budget: @plan, name: "Target")
    @writer = TransactionWriter.new(@plan)
    @month = Date.current.beginning_of_month
  end

  def put(amount, payee, category, memo: "", account: @checking, cleared: "uncleared", extra: {})
    attrs = { "account_id" => account.public_id, "date" => Date.current.iso8601, "amount" => amount, "category_id" => category&.public_id, "payee_name" => payee, "memo" => memo, "cleared" => cleared }.merge(extra)
    @writer.persist_new!(@writer.build(attrs.compact))
  end

  def categorize(rows, category_id, account: @checking)
    post bulk_users_budget_account_transactions_path(@plan.public_id, account.public_id), params: { operation: "categorize", category_id: category_id, transaction_ids: rows.map(&:public_id) }
  end

  def undo
    post users_budget_undo_path(@plan.public_id), headers: { "X-Turbo-Request-Id" => "t#{SecureRandom.hex(3)}" }
  end

  # Category activity from the live rows, month by month (a fresh sum).
  def fresh_activity(category)
    Transaction.where(budget_id: @plan.id, deleted: false, category_id: category.id).where(date: @month..@month.end_of_month).sum(:amount)
  end

  def stored_activity(category)
    MonthCategory.find_by(category_id: category.id, month: @month)&.activity.to_i
  end

  def snapshot(rows)
    rows.map { |r| r.reload.attributes.slice("date", "amount", "memo", "payee_id", "flag_color", "cleared", "approved") }
  end

  test "[engineering] three rows of different categories move to one category and activity matches a fresh sum" do
    a = put(-10_000, "Alpha", @groceries, memo: "a")
    b = put(-20_000, "Bravo", @fun, memo: "b", cleared: "cleared")
    c = put(-30_000, "Charlie", @rent, memo: "c", extra: { "flag_color" => "red" })
    before = snapshot([ a, b, c ])
    steps = UndoStep.count
    categorize([ a, b, c ], @target.public_id)
    assert_equal "3 transactions categorized as Target.", flash[:notice]
    assert_equal [ @target.id ] * 3, [ a, b, c ].map { |t| t.reload.category_id }
    assert_equal before, snapshot([ a, b, c ])
    assert_equal steps + 3, UndoStep.count # [engineering] each changed row is its own Undo step
    [ @groceries, @fun, @rent, @target ].each { |category| assert_equal fresh_activity(category), stored_activity(category), category.name }
    assert_equal(-60_000, stored_activity(@target))
    assert_equal 0, stored_activity(@groceries)
  end

  test "[engineering] a row that already has the category is not written and is counted" do
    a = put(-10_000, "Alpha", @target)
    b = put(-20_000, "Bravo", @fun)
    stamp = a.reload.updated_at
    steps = UndoStep.count
    travel 1.minute
    categorize([ a, b ], @target.public_id)
    assert_equal "2 transactions categorized as Target. 1 already had it.", flash[:notice]
    assert_equal stamp, a.reload.updated_at
    assert_equal steps + 1, UndoStep.count
    assert_equal [ @target.id, @target.id ], [ a, b ].map { |t| t.reload.category_id }
  end

  test "[engineering] an imported row keeps its approval state" do
    row = put(-10_000, "Imported", @fun, extra: { "approved" => false, "import_id" => "YNAB:-10000:2026-12-15:1" })
    assert_not row.reload.approved
    categorize([ row ], @target.public_id)
    assert_equal @target.id, row.reload.category_id
    assert_not row.approved
    assert_equal "YNAB:-10000:2026-12-15:1", row.import_id
  end

  test "[engineering] a reconciled row can be categorized" do
    row = put(-10_000, "Done", @fun, cleared: "reconciled")
    categorize([ row ], @target.public_id)
    assert_equal [ @target.id, "reconciled" ], [ row.reload.category_id, row.cleared ]
  end

  test "[engineering] Ready to Assign follows when the target is the inflow category" do
    row = put(50_000, "Refund", @groceries)
    rta = -> { MonthSerializer.new(@plan, @month).as_json.fetch(:to_be_budgeted) }
    before = rta.call
    categorize([ row ], @inflow.public_id)
    assert_equal "1 transaction categorized as #{@inflow.name}.", flash[:notice]
    assert_equal before + 50_000, rta.call
    assert_equal 0, stored_activity(@groceries)
    undo
    assert_equal before, rta.call
    assert_equal @groceries.id, row.reload.category_id
  end

  test "[engineering] card funding follows the new category for a credit card account" do
    spend = put(-40_000, "Card shop", @groceries, account: @card)
    funding = -> { CreditCardFunding.new(@plan).payment_activity(@card.id, @month) }
    before = funding.call
    categorize([ spend ], @target.public_id, account: @card)
    assert_equal "1 transaction categorized as Target.", flash[:notice]
    assert_equal @target.id, spend.reload.category_id
    assert_equal before, CreditCardFunding.new(@plan).payment_activity(@card.id, @month) # still funded spending, now from Target
    assert_equal(-40_000, stored_activity(@target))
    assert_equal 0, stored_activity(@groceries)
    assert_equal fresh_activity(@target), stored_activity(@target)
    undo
    assert_equal before, CreditCardFunding.new(@plan).payment_activity(@card.id, @month)
    assert_equal @groceries.id, spend.reload.category_id
  end

  test "[engineering] each changed row is one Undo step and each Undo restores one row" do
    a = put(-10_000, "Alpha", @groceries)
    b = put(-20_000, "Bravo", @fun)
    categorize([ a, b ], @target.public_id)
    undo
    assert_equal 1, [ a, b ].count { |t| t.reload.category_id == @target.id }
    undo
    assert_equal [ @groceries.id, @fun.id ], [ a, b ].map { |t| t.reload.category_id }
    [ @groceries, @fun, @target ].each { |category| assert_equal fresh_activity(category), stored_activity(category) }
  end

  def assert_refused(rows, category_id, message, account: @checking)
    ids = Transaction.order(:id).pluck(:id, :category_id, :updated_at)
    steps = UndoStep.count
    balances = Account.order(:id).pluck(:balance)
    categorize(rows, category_id, account: account)
    assert_match(message, flash[:alert])
    assert_match(/Nothing was changed\./, flash[:alert])
    assert_equal ids, Transaction.order(:id).pluck(:id, :category_id, :updated_at)
    assert_equal steps, UndoStep.count
    assert_equal balances, Account.order(:id).pluck(:balance)
  end

  test "[engineering] transfers, payments and loan rows refuse the whole action" do
    ok = put(-10_000, "Alpha", @groceries)
    transfer = @writer.persist_new!(@writer.build("account_id" => @checking.public_id, "date" => Date.current.iso8601, "amount" => -1_000, "transfer_account_id" => @savings.public_id))
    assert_refused([ ok, transfer ], @target.public_id, /transfer, payment or loan row/)
  end

  test "[engineering] a split row refuses with its lines message" do
    ok = put(-10_000, "Alpha", @groceries)
    split = @writer.persist_new!(@writer.build("account_id" => @checking.public_id, "date" => Date.current.iso8601, "amount" => -5_000, "payee_name" => "Split", "cleared" => "uncleared",
      "subtransactions" => [ { "amount" => -3_000, "category_id" => @groceries.public_id }, { "amount" => -2_000, "category_id" => @fun.public_id } ]))
    assert_refused([ ok, split ], @target.public_id, /A split keeps its categories on its lines/)
  end

  test "[engineering] a missing, hidden, deleted, foreign or unoffered category refuses" do
    row = put(-10_000, "Alpha", @groceries)
    assert_refused([ row ], "", /Choose a category/)
    assert_refused([ row ], "no-such-id", /isn't available/)
    other = User.create!(email_address: "other-cat@example.com", password: "password123")
    foreign = PlanLifecycle.create_plan(other, name: "Foreign").category_groups.create!(name: "X").categories.create!(budget: other.budgets.first, name: "Foreign cat")
    assert_refused([ row ], foreign.public_id, /isn't available/)
    assert_refused([ row ], @card.payment_category.public_id, /isn't available/)
    @fun.update!(hidden: true)
    assert_refused([ row ], @fun.public_id, /isn't available/)
    @rent.update!(deleted: true)
    assert_refused([ row ], @rent.public_id, /isn't available/)
  end

  test "[engineering] Inflow is not offered to a credit card, so the form's rule applies here too" do
    row = put(-10_000, "Card shop", @groceries, account: @card)
    assert_refused([ row ], @inflow.public_id, /isn't available/, account: @card)
  end

  test "[engineering] a tracking account has no categories and shows no control" do
    row = put(-10_000, "House repair", nil, account: @tracking)
    assert_refused([ row ], @target.public_id, /no categories/, account: @tracking)
    get users_budget_account_transactions_path(@plan.public_id, @tracking.public_id)
    assert_select "#dlg-categorize-selected", 0
    get users_budget_account_transactions_path(@plan.public_id, @checking.public_id)
    assert_select "#dlg-categorize-selected select[name=category_id]"
  end

  module FailOnSecondUpdate
    mattr_accessor :calls, default: 0
    mattr_accessor :armed, default: false

    def update!(*args, **options)
      FailOnSecondUpdate.calls += 1
      raise TransactionWriter::Invalid, "Stubbed failure." if FailOnSecondUpdate.armed && FailOnSecondUpdate.calls == 2

      super
    end
  end

  test "[engineering] a row the writer refuses on the second of three writes nothing" do
    rows = [ put(-10_000, "Alpha", @groceries), put(-20_000, "Bravo", @fun), put(-30_000, "Charlie", @rent) ]
    TransactionWriter.prepend(FailOnSecondUpdate)
    FailOnSecondUpdate.calls = 0
    FailOnSecondUpdate.armed = true
    begin
      assert_refused(rows, @target.public_id, /Stubbed failure/)
    ensure
      FailOnSecondUpdate.armed = false
    end
    assert_equal [ @groceries.id, @fun.id, @rent.id ], rows.map { |t| t.reload.category_id }
  end

  test "[engineering] the menu lists Inflow first, then the plan's groups, without hidden or card payment categories" do
    @fun.update!(hidden: true)
    get users_budget_account_transactions_path(@plan.public_id, @checking.public_id)
    groups = css_select("#register-categorize-category optgroup").map { |g| g["label"] }
    assert_equal "Inflow", groups.first
    assert_includes groups, "Needs"
    options = css_select("#register-categorize-category option").map(&:text)
    assert_includes options, @groceries.name
    assert_not_includes options, @fun.name
    assert_not_includes options, @card.payment_category.name
  end

  test "[engineering] another user's transaction id is not found and nothing changes" do
    other = User.create!(email_address: "other-tx@example.com", password: "password123")
    other_plan = PlanLifecycle.create_plan(other, name: "Other plan")
    other_account = Account.open!(budget: other_plan, attributes: { "name" => "Theirs", "type" => "checking", "balance" => 1_000 })
    theirs = TransactionWriter.new(other_plan).persist_new!(TransactionWriter.new(other_plan).build("account_id" => other_account.public_id, "date" => Date.current.iso8601, "amount" => -1_000, "payee_name" => "Theirs", "cleared" => "uncleared"))
    mine = put(-10_000, "Alpha", @groceries)
    assert_refused([ mine, theirs ], @target.public_id, /could not be found/)
    post bulk_users_budget_account_transactions_path(other_plan.public_id, other_account.public_id), params: { operation: "categorize", category_id: @target.public_id, transaction_ids: [ theirs.public_id ] }
    assert_response :not_found
    assert_nil theirs.reload.category_id
  end

  def starting_balance
    @checking.transactions.not_deleted.detect(&:opening_balance?) || flunk("no starting balance row")
  end

  test "[engineering] a starting balance row that does not have the category refuses the whole action, alone and mixed" do
    start = starting_balance
    assert_equal @inflow.id, start.category_id
    assert_refused([ start ], @target.public_id, /1 selected transaction is a starting balance/)
    ok = put(-10_000, "Alpha", @groceries)
    assert_refused([ ok, start ], @target.public_id, /1 selected transaction is a starting balance/)
    assert_equal @groceries.id, ok.reload.category_id
    assert_equal @inflow.id, start.reload.category_id
  end

  test "[engineering] a starting balance row that already has the category is counted, not written" do
    start = starting_balance
    steps = UndoStep.count
    categorize([ start ], @inflow.public_id)
    assert_equal "1 transaction categorized as #{@inflow.name}. 1 already had it.", flash[:notice]
    assert_equal steps, UndoStep.count
  end

  test "[engineering] the register runs the same number of queries with few and many groups" do
    count = lambda do
      queries = 0
      counter = ->(*, payload) { queries += 1 unless payload[:cached] || %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:sql].match?(/\A\s*(BEGIN|COMMIT|SAVEPOINT|RELEASE)/i) }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        get users_budget_account_transactions_path(@plan.public_id, @checking.public_id)
      end
      assert_response :success
      queries
    end
    count.call # warm up
    few = count.call
    13.times do |i|
      group = @plan.category_groups.create!(name: "Extra group #{i}")
      5.times { |j| group.categories.create!(budget: @plan, name: "Extra #{i}-#{j}") }
    end
    assert_equal few, count.call
  end

  test "[engineering] a row changed by another request between the lookup and the write is not written back" do
    row = put(-10_000, "Alpha", @groceries, memo: "first")
    other = put(-20_000, "Bravo", @fun)
    stale = Transaction.find(row.id)
    fresh_memo = "changed meanwhile"
    # The other request lands after the controller's first lookup, before the write.
    hook = Module.new do
      define_method(:bulk_problem) do |rows, operation|
        if !@changed_once && rows.any? { |r| r.id == stale.id }
          @changed_once = true
          Transaction.where(id: stale.id).update_all(memo: fresh_memo)
        end
        super(rows, operation)
      end
    end
    Users::TransactionsController.prepend(hook)
    begin
      post bulk_users_budget_account_transactions_path(@plan.public_id, @checking.public_id), params: { operation: "flag:red", transaction_ids: [ row.public_id, other.public_id ] }
    ensure
      hook.send(:remove_method, :bulk_problem)
    end
    assert_equal fresh_memo, row.reload.memo
    assert_equal "red", row.flag_color
  end

  test "[engineering] a row deleted between the lookup and the write refuses the whole action with the message of #472" do
    row = put(-10_000, "Alpha", @groceries)
    other = put(-20_000, "Bravo", @fun)
    hook = Module.new do
      define_method(:bulk_reread) do |ids|
        Transaction.where(public_id: ids.first).update_all(deleted: true)
        super(ids)
      end
    end
    Users::TransactionsController.prepend(hook)
    begin
      steps = UndoStep.count
      post bulk_users_budget_account_transactions_path(@plan.public_id, @checking.public_id), params: { operation: "categorize", category_id: @target.public_id, transaction_ids: [ row.public_id, other.public_id ] }
      assert_equal "Some selected transactions could not be found. Nothing was changed.", flash[:alert]
      assert_equal @fun.id, other.reload.category_id
      assert_equal steps, UndoStep.count
    ensure
      hook.send(:remove_method, :bulk_reread)
    end
  end

  test "[engineering] a row that became a loan payment between the lookup and the write refuses all of Categorize" do
    row = put(-10_000, "Alpha", @groceries)
    hook = Module.new do
      define_method(:bulk_reread) do |ids|
        Transaction.where(public_id: ids).update_all(transfer_account_id: nil, loan_kind: "payment")
        super(ids)
      end
    end
    Users::TransactionsController.prepend(hook)
    begin
      post bulk_users_budget_account_transactions_path(@plan.public_id, @checking.public_id), params: { operation: "categorize", category_id: @target.public_id, transaction_ids: [ row.public_id ] }
      assert_match(/transfer, payment or loan row/, flash[:alert])
      assert_equal @groceries.id, row.reload.category_id
    ensure
      hook.send(:remove_method, :bulk_reread)
    end
  end
end
