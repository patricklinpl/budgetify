require "test_helper"

# #62 REG-03 / REG-04 bulk actions and the #317 caveat gaps. Synthetic data only.
# The guardrail under test: the number of selected rows always equals the number
# of rows changed, and a refusal changes nothing.
class RegisterBulkActionsTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(email_address: "bulk@example.com", password: "password123")
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Bulk plan")
    @checking = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    @savings = Account.open!(budget: @plan, attributes: { "name" => "Savings", "type" => "savings", "balance" => 50_000 })
    group = @plan.category_groups.create!(name: "Needs")
    @groceries = group.categories.create!(budget: @plan, name: "Groceries")
    @fun = group.categories.create!(budget: @plan, name: "Fun")
    @writer = TransactionWriter.new(@plan)
    @a = put(-10_000, "Corner Shop", memo: "a")
    @b = put(-2_500, "Bakery", memo: "b")
    @c = put(-4_000, "Pharmacy", memo: "c")
  end

  def put(amount, payee, memo: "", cleared: "uncleared", account: @checking, extra: {})
    attrs = { "account_id" => account.public_id, "date" => Date.current.iso8601, "amount" => amount, "category_id" => @groceries.public_id, "payee_name" => payee, "memo" => memo, "cleared" => cleared }.merge(extra)
    @writer.persist_new!(@writer.build(attrs))
  end

  def bulk(operation, rows, memo: nil, account: @checking, extra: {})
    post bulk_users_budget_account_transactions_path(@plan.public_id, account.public_id), params: { operation: operation, memo: memo, transaction_ids: rows.map(&:public_id) }.merge(extra)
  end

  def live_count = @checking.transactions.not_deleted.count

  test "[reference] Memo changes only the selected rows and the notice count equals the selected count" do
    bulk("memo", [ @a, @b ], memo: "bulk memo")
    assert_equal "2 transactions updated.", flash[:notice]
    assert_equal [ "bulk memo", "bulk memo", "c" ], [ @a, @b, @c ].map { |t| t.reload.memo }
    assert_equal [ -10_000, -2_500, -4_000 ], [ @a, @b, @c ].map { |t| t.reload.amount }
    assert_equal @groceries.id, @a.reload.category_id
  end

  test "[reference] Clear moves the selected rows from uncleared to cleared balance and leaves the rest" do
    before = @checking.reload.attributes.slice("cleared_balance", "uncleared_balance", "balance")
    bulk("clear", [ @a, @b ])
    assert_equal "2 transactions cleared.", flash[:notice]
    @checking.reload
    assert_equal before["balance"], @checking.balance
    assert_equal before["cleared_balance"] - 12_500, @checking.cleared_balance
    assert_equal before["uncleared_balance"] + 12_500, @checking.uncleared_balance
    assert_equal %w[cleared cleared uncleared], [ @a, @b, @c ].map { |t| t.reload.cleared }
  end

  test "[reference] Duplicate adds another parent per selected row and a split copies its lines once" do
    split = @writer.persist_new!(@writer.build("account_id" => @checking.public_id, "date" => Date.current.iso8601, "amount" => -5_000, "payee_name" => "Split Shop", "cleared" => "uncleared",
      "subtransactions" => [ { "amount" => -3_000, "category_id" => @groceries.public_id, "memo" => "one" }, { "amount" => -2_000, "category_id" => @fun.public_id, "memo" => "two" } ]))
    balance = @checking.reload.balance
    n = live_count
    bulk("duplicate", [ @a, split ])
    assert_equal "2 transactions duplicated.", flash[:notice]
    assert_equal n + 2, live_count
    assert_equal balance - 15_000, @checking.reload.balance
    copy = @checking.transactions.not_deleted.where(payee: split.payee).where.not(id: split.id).sole
    assert_equal [ -3_000, -2_000 ], copy.sub_transactions.not_deleted.order(:id).map(&:amount)
    assert_equal 2, split.reload.sub_transactions.count
  end

  test "[reference] Delete removes the selected rows with no confirmation and restores the balance" do
    balance = @checking.reload.balance
    bulk("delete", [ @a, @c ])
    assert_equal "2 transactions deleted.", flash[:notice]
    assert_equal [ true, false, true ], [ @a, @b, @c ].map { |t| t.reload.deleted }
    assert_equal balance + 14_000, @checking.reload.balance
  end

  test "[engineering] more than the limit is refused before any write" do
    rows = Array.new(Users::TransactionsController::BULK_LIMIT + 1) { |i| put(-100, "Bulk #{i}") }
    n = live_count
    bulk("delete", rows)
    assert_match(/Select at most 25 transactions/, flash[:alert])
    assert_equal n, live_count
  end

  test "[engineering] an unknown or other-account id refuses the whole action" do
    other = put(-700, "Elsewhere", account: @savings)
    bulk("memo", [ @a, other ], memo: "nope")
    assert_match(/1 of the 2 selected transactions could not be found. Nothing was changed./, flash[:alert])
    assert_equal "a", @a.reload.memo
    bulk("delete", [ @a, @a ])
    assert_match(/more than once/, flash[:alert])
    assert_not @a.reload.deleted
  end

  test "[engineering] reconciled rows refuse Clear and Delete but take a Memo" do
    rec = put(-900, "Reconciled Shop", cleared: "reconciled")
    bulk("clear", [ @a, rec ])
    assert_match(/1 selected transaction is reconciled. Nothing was changed./, flash[:alert])
    assert_equal "uncleared", @a.reload.cleared
    bulk("delete", [ rec ])
    assert_not rec.reload.deleted
    bulk("memo", [ rec ], memo: "ok")
    assert_equal "ok", rec.reload.memo
    assert_equal "reconciled", rec.cleared
  end

  test "[engineering] transfers, scheduled rows, empty selections, long memos and bad operations change nothing" do
    transfer = @writer.persist_new!(@writer.build("account_id" => @checking.public_id, "date" => Date.current.iso8601, "amount" => -1_000, "transfer_account_id" => @savings.public_id))
    n = live_count
    bulk("delete", [ @a, transfer ])
    assert_match(/transfer, payment or loan row/, flash[:alert])
    assert_equal n, live_count
    bulk("delete", [ @a ], extra: { scheduled_ids: [ "x" ] })
    assert_match(/Scheduled transactions/, flash[:alert])
    bulk("delete", [])
    assert_match(/at least one/, flash[:alert])
    bulk("memo", [ @a ], memo: "x" * 201)
    assert_match(/at most 200/, flash[:alert])
    bulk("explode", [ @a ])
    assert_match(/Choose Memo/, flash[:alert])
    assert_not @a.reload.deleted
    assert_equal "a", @a.memo
  end

  test "flag, payee and category survive Memo and Clear" do
    @a.update!(flag_color: "red", flag_name: "Check")
    bulk("memo", [ @a ], memo: "m")
    bulk("clear", [ @a ])
    @a.reload
    assert_equal [ "red", "Check", "Corner Shop", @groceries.id ], [ @a.flag_color, @a.flag_name, @a.payee.name, @a.category_id ]
  end

  test "another user's plan or account is a 404 for bulk and export_selected" do
    stranger = User.create!(email_address: "stranger@example.com", password: "password123")
    foreign = PlanLifecycle.create_plan(stranger, name: "Foreign")
    foreign_account = Account.open!(budget: foreign, attributes: { "name" => "Theirs", "type" => "checking", "balance" => 1_000 })
    post bulk_users_budget_account_transactions_path(foreign.public_id, foreign_account.public_id), params: { operation: "delete", transaction_ids: [ @a.public_id ] }
    assert_response :not_found
    post export_selected_users_budget_account_transactions_path(foreign.public_id, foreign_account.public_id), params: { transaction_ids: [ @a.public_id ] }
    assert_response :not_found
    post export_selected_users_budget_account_transactions_path(@plan.public_id, foreign_account.public_id), params: { transaction_ids: [ @a.public_id ] }
    assert_response :not_found
    assert_not @a.reload.deleted
  end

  test "export_selected: splits export one row per line, the formula guard applies, over-limit and unknown ids are refused" do
    split = @writer.persist_new!(@writer.build("account_id" => @checking.public_id, "date" => Date.current.iso8601, "amount" => -5_000, "payee_name" => "=SUM(A1)", "cleared" => "uncleared",
      "subtransactions" => [ { "amount" => -3_000, "category_id" => @groceries.public_id }, { "amount" => -2_000, "category_id" => @fun.public_id } ]))
    post export_selected_users_budget_account_transactions_path(@plan.public_id, @checking.public_id), params: { transaction_ids: [ split.public_id ] }
    assert_response :success
    lines = response.body.split("\r\n")
    assert_equal 3, lines.size
    assert_includes lines[1], "Split (1/2)"
    assert_includes lines[2], "Split (2/2)"
    assert_includes lines[1], "\"'=SUM(A1)\""
    post export_selected_users_budget_account_transactions_path(@plan.public_id, @checking.public_id), params: { transaction_ids: [ @a.public_id, "missing" ] }
    assert_match(/could not be found. Nothing was exported./, flash[:alert])
    post export_selected_users_budget_account_transactions_path(@plan.public_id, @checking.public_id), params: { transaction_ids: Array.new(501) { |i| "id#{i}" } }
    assert_match(/Select at most 500/, flash[:alert])
  end

  # Makes the Nth destroy! raise, to prove a failure part-way through a batch
  # rolls back the rows already written.
  module FailOnNthDestroy
    class << self
      attr_accessor :fail_on, :calls
    end

    def destroy!(transaction, **options)
      FailOnNthDestroy.calls = FailOnNthDestroy.calls.to_i + 1
      raise TransactionWriter::Invalid, "Stubbed failure." if FailOnNthDestroy.calls == FailOnNthDestroy.fail_on

      super
    end
  end

  test "[engineering] a failure on the 2nd of 3 rows rolls back the 1st: nothing changed, balance and Undo steps untouched" do
    # Record one real Undo step first so the history count is meaningful.
    bulk("memo", [ @a ], memo: "first")
    rows = [ @a, @b, @c ]
    balance = @checking.reload.balance
    steps = UndoStep.count
    TransactionWriter.prepend(FailOnNthDestroy)
    FailOnNthDestroy.fail_on = 2
    FailOnNthDestroy.calls = 0
    begin
      bulk("delete", rows)
    ensure
      FailOnNthDestroy.fail_on = nil
    end
    assert_equal 2, FailOnNthDestroy.calls
    assert_match(/Stubbed failure. Nothing was changed./, flash[:alert])
    assert_equal [ false, false, false ], rows.map { |t| t.reload.deleted }
    assert_equal balance, @checking.reload.balance
    assert_equal steps, UndoStep.count
  end

  test "[engineering] exactly the limit works and one more is refused" do
    limit = Users::TransactionsController::BULK_LIMIT
    rows = Array.new(limit) { |i| put(-100, "Limit #{i}") }
    bulk("memo", rows, memo: "at limit")
    assert_equal "#{limit} transactions updated.", flash[:notice]
    assert_equal [ "at limit" ], rows.map { |t| t.reload.memo }.uniq
    one_more = put(-100, "One more")
    bulk("memo", rows + [ one_more ], memo: "over limit")
    assert_match(/Select at most #{limit} transactions at a time. You selected #{limit + 1}./, flash[:alert])
    assert_equal [ "at limit" ], rows.map { |t| t.reload.memo }.uniq
    assert_equal "", one_more.reload.memo
  end
end
