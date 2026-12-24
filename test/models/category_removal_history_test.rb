require "test_helper"

class CategoryRemovalHistoryTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Removal")
    @history = UndoHistory.new(user: @user, budget: @plan, session_key: "one", token: "test")
    group = @plan.category_groups.create!(name: "Audit")
    @source = group.categories.create!(name: "Source", budget: @plan)
    @dest = group.categories.create!(name: "Destination", budget: @plan)
    @account = @plan.accounts.create!(name: "Cash", type: "cash")
    @month = Date.current.beginning_of_month
  end

  test "split, schedule, view overlap, pairing, snooze and delta stamps survive replay" do
    loan = Account.open!(budget: @plan, attributes: { "name" => "Loan", "type" => "autoLoan", "balance" => 0, "paired_category_id" => @source.id })
    view = @plan.saved_views.create!(name: "Both")
    view.categories << [ @source, @dest ]
    txn = @plan.transactions.create!(account: @account, date: Date.current, amount: -3000, cleared: "cleared", approved: true)
    line = txn.sub_transactions.create!(category: @source, amount: -4000)
    other = txn.sub_transactions.create!(category: @dest, amount: 1000)
    TransactionWriter.new(@plan).apply_all_amounts!(txn, +1)
    parent = @plan.scheduled_transactions.create!(account: @account, date_first: Date.current, date_next: Date.current, frequency: "monthly", amount: -500)
    scheduled = parent.scheduled_sub_transactions.create!(category: @source, amount: -500)
    @source.month_category_for(@month).update!(snoozed: true, budgeted: 5000)
    @dest.month_category_for(@month).update!(budgeted: 2000)
    remove
    assert_equal [ @dest.id ], view.categories.reload.ids
    cursor = @plan.reload.server_knowledge
    @history.undo!
    assert_equal [ @source.id, @dest.id ].sort, view.categories.reload.ids.sort
    assert_equal [ @source.id, @source.id, @source.id, @dest.id ], [ loan.reload.paired_category_id, line.reload.category_id, scheduled.reload.category_id, other.reload.category_id ]
    [ line, parent, @source, @dest ].each { |row| assert_operator row.reload.knowledge, :>, cursor }
    assert @source.month_category_for(@month).snoozed
    assert_equal 2000, @dest.month_category_for(@month).budgeted
    @history.redo!
    assert_equal [ @dest.id ] * 3, [ loan.reload.paired_category_id, line.reload.category_id, scheduled.reload.category_id ]
    assert_equal 7000, @dest.month_category_for(@month).budgeted
  end

  test "changed target refuses undo, new source history refuses redo without moving the cursor" do
    @source.month_category_for(@month).update!(budgeted: 1000)
    remove
    @dest.update!(goal_target: 9000)
    assert_stale
    assert @source.reload.deleted?
    @dest.update!(goal_target: nil)
    @history.undo!
    @source.month_category_for(@month).update!(activity: -500)
    assert_stale(redoing: true)
    assert_not @source.reload.deleted?
  end

  test "returning an assignment restores the deleted view and refuses a reused name atomically" do
    view = @plan.saved_views.create!(name: "Mine")
    view.categories << @source
    @source.month_category_for(@month).update!(budgeted: -1000)
    remove(nil)
    conflict = @plan.saved_views.create!(name: "Mine")
    assert_stale
    assert @source.reload.deleted?
    conflict.destroy!
    @history.undo!
    assert_equal [ @source.id ], SavedView.find(view.id).category_ids
    assert_equal(-1000, @source.month_category_for(@month).budgeted)
    @history.redo!
    assert_not SavedView.exists?(view.id)
  end

  test "oversized deletion clears older steps and still commits" do
    @history.record!(kind: :assign, before: {}, after: {})
    @plan.saved_views.create!(name: "Large").categories << @source
    rows = 3000.times.map { |i| { category_id: @source.id, month: @month + i.months, snoozed: true } }
    MonthCategory.insert_all!(rows)
    remove(nil)
    assert @source.reload.deleted?
    assert_empty @history.steps
    assert_equal UndoHistory::CLEARED, @history.notice
  end

  test "a changed moved row beyond the first guard batch blocks the entire replay" do
    rows = 501.times.map do
      { budget_id: @plan.id, account_id: @account.id, category_id: @source.id, public_id: SecureRandom.uuid,
        date_first: Date.current, date_next: Date.current, frequency: "monthly", amount: -500 }
    end
    ScheduledTransaction.insert_all!(rows)
    remove
    last = @plan.scheduled_transactions.order(:id).last
    last.update!(memo: "Another tab")
    assert_stale
    assert_equal 501, @plan.scheduled_transactions.where(category_id: @dest.id).count
    last.update!(memo: nil)
    @history.undo!
    assert_equal 501, @plan.scheduled_transactions.where(category_id: @source.id).count
  end

  private
    def remove(destination = @dest)
      CategoryRemoval.delete_category!(@source, replacement: destination, return_assigned: true, user: @user, history: @history)
    end

    def assert_stale(redoing: false)
      state = -> { [ @plan.reload.server_knowledge, @history.steps.pluck(:undone), @plan.money_movements.count, MonthCategory.order(:id).pluck(:category_id, :month, :budgeted, :activity) ] }
      before = state.call
      assert_raises(UndoHistory::Refused) { redoing ? @history.redo! : @history.undo! }
      assert_equal before, state.call
    end
end
