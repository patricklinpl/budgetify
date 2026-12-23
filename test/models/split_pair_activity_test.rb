require "test_helper"
require_relative "../test_helpers/ledger_invariants"

# #456 A transfer has two rows. When one is a split, deleting, unlinking,
# redirecting or re-dating the transfer from the other row returns, moves or
# keeps exactly the activity that the split's lines took, and Undo and Redo
# restore every figure.
#
# Amounts are in milliunits. The numbers of the first test are what `main`
# gave: a split of -40.00 in House (a tracking account) with Groceries lines,
# the transfer deleted from Checking, left Groceries at -40.00 with both
# accounts back at 0.
class SplitPairActivityTest < ActiveSupport::TestCase
  include LedgerInvariants

  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Split pairs")
    @checking = @plan.accounts.create!(name: "Checking", type: "checking")
    @savings = @plan.accounts.create!(name: "Savings", type: "savings")
    @cash = @plan.accounts.create!(name: "Cash", type: "cash")
    @card = @plan.accounts.create!(name: "Card", type: "creditCard")
    @house = @plan.accounts.create!(name: "House", type: "otherAsset", on_budget: false)
    @pension = @plan.accounts.create!(name: "Pension", type: "otherAsset", on_budget: false)
    group = @plan.category_groups.create!(name: "Everyday")
    @groceries = group.categories.create!(budget: @plan, name: "Groceries")
    @dining = group.categories.create!(budget: @plan, name: "Dining")
    @today = Date.current
    @earlier = (@today - 40).beginning_of_month + 4
    @history = UndoHistory.new(user: @user, budget: @plan, session_key: "s", token: "t")
    @writer = TransactionWriter.new(@plan, history: @history)
  end

  def activity(category, month = @today) = category.month_categories.find_by(month: month.beginning_of_month)&.activity.to_i

  # A split stored the way versions before #437/#445 did: both rows live and
  # linked, the lines categorized, written straight to the tables.
  def old_split(account, other, amount, entries, category: nil, date: @today)
    row = @plan.transactions.create!(account: account, date: date, amount: amount, transfer_account: other, payee: other.transfer_payee, cleared: "cleared")
    entries.each { |entry| row.sub_transactions.create!(entry) }
    pair = @plan.transactions.create!(account: other, date: date, amount: -amount, transfer_account: account, payee: account.transfer_payee, cleared: "cleared", category: category, transfer_transaction: row)
    row.update_columns(transfer_transaction_id: pair.id)
    [ row, pair ].each { |r| @writer.effects!(r, +1) }
    [ row.reload, pair.reload ]
  end

  def lines(*amounts, category: @groceries) = amounts.map { |amount| { amount: amount, category: category } }

  def written
    Transaction.transaction { yield }
  end

  def figures = ledger_figures(@plan)

  # Runs the write, then Undo and Redo, and checks the figures are the ones
  # before, after and after again.
  # `money` is true to check Ready to Assign plus the categories against the
  # money in every state, :after to check it only in the states the write
  # leaves (the state before holds a row saved the old way, which counts its
  # money twice), false for hand-built states that never held it.
  def assert_undoable(money: true)
    before = figures
    yield
    after = figures
    assert_ledger_consistent(@plan, label: "after the write")
    assert_money_kept(@plan, label: "after the write") if money
    written { @history.undo! }
    assert_same_figures before, figures, "Undo restores every row, line and figure"
    assert_ledger_consistent(@plan, label: "after Undo")
    assert_money_kept(@plan, label: "after Undo") if money == true
    written { @history.redo! }
    assert_same_figures after, figures, "Redo restores them again"
    assert_ledger_consistent(@plan, label: "after Redo")
    assert_money_kept(@plan, label: "after Redo") if money
  end

  # ---- the tracking account case, reproduced on main first ----

  test "deleting a split transfer to a tracking account from the tracking side returns the lines' activity" do
    row = written { @writer.persist_new!(@writer.build("account_id" => @checking.public_id, "date" => @today.iso8601, "amount" => -40_000,
      "transfer_account_id" => @house.public_id, "subtransactions" => [ { "amount" => -30_000, "category_id" => @groceries.public_id }, { "amount" => -10_000, "category_id" => @dining.public_id } ])) }
    pair = row.reload.transfer_transaction
    assert_equal [ -40_000, 40_000 ], [ @checking.reload.balance, @house.reload.balance ]
    assert_equal [ -30_000, -10_000 ], [ activity(@groceries), activity(@dining) ]

    assert_undoable { written { @writer.destroy!(pair) } }
    written { @writer.destroy!(pair.reload) } if pair.reload.deleted == false
    assert_equal [ 0, 0 ], [ @checking.reload.balance, @house.reload.balance ]
    assert_equal [ 0, 0 ], [ activity(@groceries), activity(@dining) ]
    assert row.reload.deleted
  end

  test "deleting a split in a tracking account from the on-budget side returns the lines' activity" do
    row, pair = old_split(@house, @checking, -40_000, lines(-40_000))
    assert_equal(-40_000, activity(@groceries))
    assert_undoable(money: false) { written { @writer.destroy!(pair) } }
    written { @writer.destroy!(pair.reload) } unless pair.reload.deleted
    assert_equal 0, activity(@groceries)
    assert row.reload.deleted
  end

  # ---- rows saved the old way: categorized transfers between on-budget accounts ----

  test "deleting from the side opposite a split returns every line's activity" do
    row, pair = old_split(@checking, @savings, -50_000, lines(-30_000, -20_000, category: @groceries).tap { |l| l[1][:category] = @dining })
    assert_equal [ -30_000, -20_000 ], [ activity(@groceries), activity(@dining) ]
    assert_undoable(money: :after) { written { @writer.destroy!(pair) } }
    written { @writer.destroy!(pair.reload) } unless pair.reload.deleted
    assert_equal [ 0, 0 ], [ activity(@groceries), activity(@dining) ]
    assert_equal [ 0, 0 ], [ @checking.reload.balance, @savings.reload.balance ]
    assert row.reload.deleted
  end

  # #483 The row opposite a split cannot be unlinked by its payee; the split keeps its lines.
  test "unlinking from the side opposite a split is refused and the lines' activity stays" do
    row, pair = old_split(@checking, @savings, -50_000, lines(-50_000))
    before = figures
    [ { "payee_name" => "Corner shop" }, { "payee_id" => nil } ].each do |change|
      error = assert_raises(TransactionWriter::Invalid) { written { @writer.update!(pair.reload, change, rebuild_subs: false) } }
      assert_equal format(TransactionWriter::SPLIT_PAIR_LOCKED, account: "Checking"), error.message
    end
    assert_equal before, figures
    assert_equal false, row.reload.deleted
  end

  # A split to a tracking account keeps its line categories, so its lines'
  # activity follows the row. (Between two on-budget accounts any save from
  # either side clears the categories, as since #437, and returns the activity.)
  def tracked_split(date: @today)
    row = written { @writer.persist_new!(@writer.build("account_id" => @checking.public_id, "date" => date.iso8601, "amount" => -50_000,
      "transfer_account_id" => @house.public_id, "subtransactions" => [ { "amount" => -30_000, "category_id" => @groceries.public_id }, { "amount" => -20_000, "category_id" => @dining.public_id } ])) }
    [ row.reload, row.transfer_transaction ]
  end

  test "a date change from the side opposite a split moves the lines' activity to the new month" do
    row, pair = tracked_split(date: @earlier)
    assert_equal [ -30_000, -20_000 ], [ activity(@groceries, @earlier), activity(@dining, @earlier) ]
    assert_undoable { written { @writer.update!(pair, { "date" => @today.iso8601 }, rebuild_subs: false) } }
    written { @writer.update!(pair.reload, { "date" => @today.iso8601 }, rebuild_subs: false) } if row.reload.date == @earlier
    assert_equal [ 0, 0 ], [ activity(@groceries, @earlier), activity(@dining, @earlier) ]
    assert_equal [ -30_000, -20_000 ], [ activity(@groceries, @today), activity(@dining, @today) ]
    assert_equal @today, row.reload.date
  end

  test "memo, cleared, approved and flag changes from the opposite side keep the lines' activity" do
    row, pair = tracked_split
    change = { "memo" => "m", "cleared" => "uncleared", "approved" => true, "flag_color" => "red" }
    flagged = ->(r) { r.reload.flag_color }
    assert_undoable { written { @writer.update!(pair, change, rebuild_subs: false) } }
    written { @writer.update!(pair.reload, change, rebuild_subs: false) } unless row.reload.memo == "m"
    assert_equal [ "m", "uncleared", true, "red" ], [ row.memo, row.cleared, row.approved, flagged.(pair) ]
    assert_equal [ -30_000, -20_000 ], [ activity(@groceries), activity(@dining) ]
  end

  test "on-budget rows saved the old way lose their line categories on an edit from either side, and the activity comes back" do
    row, pair = old_split(@checking, @savings, -50_000, lines(-50_000), date: @earlier)
    assert_undoable(money: :after) { written { @writer.update!(pair, { "date" => @today.iso8601 }, rebuild_subs: false) } }
    written { @writer.update!(pair.reload, { "date" => @today.iso8601 }, rebuild_subs: false) } if row.reload.date == @earlier
    assert_equal [ 0, 0 ], [ activity(@groceries, @earlier), activity(@groceries, @today) ]
    assert_nil row.sub_transactions.sole.category_id
  end

  test "a different amount or another transfer account from the opposite side is refused, naming the split's account, and nothing is written" do
    row, pair = old_split(@checking, @savings, -50_000, lines(-50_000))
    before = figures
    [ { "amount" => 60_000 }, { "transfer_account_id" => @cash.public_id }, { "payee_id" => @cash.transfer_payee.public_id } ].each do |change|
      error = assert_raises(TransactionWriter::Invalid) { written { @writer.update!(pair.reload, change, rebuild_subs: false) } }
      assert_equal format(TransactionWriter::SPLIT_PAIR_LOCKED, account: "Checking"), error.message
      assert_equal before, figures
    end
    assert_raises(TransactionWriter::Invalid) { written { @writer.update!(pair.reload, { "memo" => "x" }, rebuild_subs: false, move_to_account: @cash) } }
    assert_equal before, figures
    # The same amount is not a change.
    written { @writer.update!(pair.reload, { "amount" => 50_000, "memo" => "ok" }, rebuild_subs: false) }
    assert_equal "ok", row.reload.memo
    assert_ledger_consistent(@plan)
  end

  test "the register form's path refuses from the opposite side with the same message" do
    _row, pair = old_split(@checking, @savings, -50_000, lines(-50_000))
    error = assert_raises(TransactionWriter::Invalid) { written { @writer.update!(pair, { "amount" => 70_000 }, rebuild_subs: true) } }
    assert_includes error.message, "other side of a split in Checking"
  end

  # ---- redirecting from the split's own side ----

  test "redirecting a split transfer from the split's side to another tracking account moves only the pair" do
    row, pair = tracked_split
    assert_undoable { written { @writer.update!(row, { "transfer_account_id" => @pension.public_id }, rebuild_subs: false) } }
    written { @writer.update!(row.reload, { "transfer_account_id" => @pension.public_id }, rebuild_subs: false) } unless row.reload.transfer_account_id == @pension.id
    assert_equal [ 0, 50_000 ], [ @house.reload.balance, @pension.reload.balance ]
    assert_equal [ -30_000, -20_000 ], [ activity(@groceries), activity(@dining) ]
    assert_equal @pension.id, pair.reload.account_id
  end

  test "redirecting a split transfer to an on-budget account takes the line categories off and returns their activity" do
    row, = tracked_split
    assert_undoable { written { @writer.update!(row, { "transfer_account_id" => @savings.public_id }, rebuild_subs: false) } }
    written { @writer.update!(row.reload, { "transfer_account_id" => @savings.public_id }, rebuild_subs: false) } unless row.reload.transfer_account_id == @savings.id
    assert_equal [ 0, 0 ], [ activity(@groceries), activity(@dining) ]
    assert_equal [ 50_000, 0 ], [ @savings.reload.balance, @house.reload.balance ]
  end

  test "unlinking a split transfer from the split's side keeps its lines and removes the pair" do
    row, pair = tracked_split
    assert_undoable { written { @writer.update!(row, { "payee_name" => "Market" }, rebuild_subs: false) } }
    written { @writer.update!(row.reload, { "payee_name" => "Market" }, rebuild_subs: false) } unless pair.reload.deleted
    assert pair.reload.deleted
    assert_equal [ -30_000, -20_000 ], [ activity(@groceries), activity(@dining) ]
    assert_equal 0, @house.reload.balance
  end

  # ---- the other side of a transfer to a tracking account ----

  test "a transfer redirected to a tracking account clears the category on that side and returns its activity" do
    # Saved the old way: both sides categorized, the pair in Savings holds Dining.
    row = @plan.transactions.create!(account: @checking, date: @today, amount: -20_000, transfer_account: @savings, payee: @savings.transfer_payee, cleared: "cleared", category: @groceries)
    pair = @plan.transactions.create!(account: @savings, date: @today, amount: 20_000, transfer_account: @checking, payee: @checking.transfer_payee,
      cleared: "cleared", category: @dining, transfer_transaction: row)
    row.update_columns(transfer_transaction_id: pair.id)
    [ row, pair ].each { |r| @writer.effects!(r, +1) }
    assert_equal [ -20_000, 20_000 ], [ activity(@groceries), activity(@dining) ]

    assert_undoable { written { @writer.update!(row, { "transfer_account_id" => @house.public_id }, rebuild_subs: false) } }
    written { @writer.update!(row.reload, { "transfer_account_id" => @house.public_id }, rebuild_subs: false) } unless pair.reload.account_id == @house.id
    pair.reload
    assert_equal [ @house.id, nil ], [ pair.account_id, pair.category_id ]
    assert_equal [ -20_000, 0 ], [ activity(@groceries), activity(@dining) ]
    assert_equal 20_000, @house.reload.balance
  end

  # ---- the counterparts of a pair's own split transfers ----

  test "deleting a transfer whose pair is a split with a transfer line takes the line's counterpart too" do
    # Savings holds a split with a -30.00 line to Cash; its transfer to Checking is the other side.
    split, plain = old_split(@savings, @checking, -50_000, [ { amount: -20_000, memo: "a" }, { amount: -30_000, memo: "b" } ])
    line = split.sub_transactions.find_by!(amount: -30_000)
    counterpart = nil
    written do
      line.update!(transfer_account: @cash, payee: @cash.transfer_payee)
      counterpart = @plan.transactions.create!(account: @cash, date: @today, amount: 30_000, transfer_account: @savings, payee: @savings.transfer_payee, cleared: "cleared")
      line.update!(transfer_transaction_id: counterpart.id)
      counterpart.apply_amounts!(+1)
    end
    assert_equal 30_000, @cash.reload.balance
    assert_ledger_consistent(@plan)

    assert_undoable(money: false) { written { @writer.destroy!(plain.reload) } }
    written { @writer.destroy!(plain.reload) } unless plain.reload.deleted
    assert counterpart.reload.deleted, "the line's counterpart goes with its split"
    assert_equal [ 0, 0, 0 ], [ @checking.reload.balance, @savings.reload.balance, @cash.reload.balance ]
  end

  test "a date change from the plain side keeps the linked dates but not their cleared state in step" do
    split, plain = old_split(@savings, @checking, -50_000, [ { amount: -20_000 }, { amount: -30_000 } ])
    line = split.sub_transactions.find_by!(amount: -30_000)
    counterpart = nil
    written do
      line.update!(transfer_account: @cash, payee: @cash.transfer_payee)
      counterpart = @plan.transactions.create!(account: @cash, date: @today, amount: 30_000, transfer_account: @savings, payee: @savings.transfer_payee, cleared: "cleared")
      line.update!(transfer_transaction_id: counterpart.id)
      counterpart.apply_amounts!(+1)
    end
    assert_undoable(money: false) { written { @writer.update!(plain.reload, { "cleared" => "uncleared", "date" => (@today - 1).iso8601 }, rebuild_subs: false) } }
    written { @writer.update!(plain.reload, { "cleared" => "uncleared", "date" => (@today - 1).iso8601 }, rebuild_subs: false) } unless plain.reload.cleared == "uncleared"
    assert_equal [ "uncleared", "cleared", "cleared" ], [ plain.reload.cleared, split.reload.cleared, counterpart.reload.cleared ]
    assert_equal [ @today - 1 ] * 3, [ plain.date, split.date, counterpart.date ]
    assert_equal 30_000, @cash.reload.balance
  end
end
