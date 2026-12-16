require "test_helper"

# Split-transfer children (#60). The reference vector, 2026-11-23: a Savings
# split of 30 outflow with children 40 outflow and 10 inflow; changing the
# 40 child's payee to "Transfer : Cash" keeps Savings unchanged, moves Cash by
# +40 and adds a 40 inflow from Savings to the Cash register. Undo removes the
# counterpart and restores both balances. Amounts here are whole dollars.
class SplitTransferTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Split transfer plan")
    @savings = @plan.accounts.create!(name: "Savings", type: "savings")
    @cash = @plan.accounts.create!(name: "Cash", type: "cash")
    group = @plan.category_groups.create!(name: "Everyday")
    @groceries = group.categories.create!(budget: @plan, name: "Groceries")
    @dining = group.categories.create!(budget: @plan, name: "Dining")
    @history = UndoHistory.new(user: @user, budget: @plan, session_key: "s1", token: "tok")
    @writer = TransactionWriter.new(@plan, history: @history)
    @today = Date.current
  end

  def activity(category) = category.month_categories.find_by(month: @today.beginning_of_month)&.activity.to_i

  def create_split(children)
    Transaction.transaction do
      @writer.persist_new!(@writer.build("account_id" => @savings.public_id, "date" => @today.iso8601, "amount" => children.sum { |c| c["amount"] },
        "payee_name" => "Mixed", "memo" => "parent memo", "subtransactions" => children))
    end
  end

  def resplit(transaction, children, extra = {})
    Transaction.transaction do
      @writer.update!(transaction, { "amount" => children.sum { |c| c["amount"] }, "category_id" => nil, "subtransactions" => children }.merge(extra), rebuild_subs: true)
    end
  end

  def to_cash(amount, memo: nil) = { "amount" => amount, "transfer_account_id" => @cash.public_id, "memo" => memo }
  def groceries(amount) = { "amount" => amount, "category_id" => @groceries.public_id }
  def counterparts = @cash.transactions.not_deleted.where(transfer_account_id: @savings.id)

  test "the reference vector: a transfer child moves the other account and adds its counterpart, Undo removes it" do
    split = create_split([ groceries(-40_000), groceries(10_000) ])
    assert_equal(-30_000, @savings.reload.balance)
    assert_equal 0, @cash.reload.balance
    assert_equal(-30_000, activity(@groceries))

    resplit(split, [ to_cash(-40_000), groceries(10_000) ])
    assert_equal(-30_000, @savings.reload.balance, "the parent moves Savings once, unchanged")
    assert_equal 40_000, @cash.reload.balance
    assert_equal 10_000, activity(@groceries), "the transfer child has no category"

    pair = counterparts.sole
    child = split.reload.sub_transactions.find_by!(transfer_account_id: @cash.id)
    assert_equal 40_000, pair.amount
    assert_equal split.date, pair.date
    assert_equal "parent memo", pair.memo, "a child without a memo lends the parent's"
    assert_equal @savings.transfer_payee, pair.payee
    assert_nil pair.category
    assert_equal pair.id, child.transfer_transaction_id
    assert_equal @cash.transfer_payee, child.payee
    assert_nil child.category

    @history.undo!
    assert_equal 0, counterparts.count
    assert_equal 0, @cash.reload.balance
    assert_equal(-30_000, @savings.reload.balance)
    assert_equal(-30_000, activity(@groceries))
    assert_equal [ [ -40_000, @groceries.id ], [ 10_000, @groceries.id ] ], split.reload.sub_transactions.order(:amount).pluck(:amount, :category_id)

    @history.redo!
    assert_equal 40_000, @cash.reload.balance
    assert_equal 1, counterparts.count
  end

  test "creating a split with a transfer child, as the API does with a transfer payee id" do
    split = create_split([ { "amount" => -25_000, "payee_id" => @cash.transfer_payee.public_id, "memo" => "to cash" }, groceries(-5_000) ])
    assert_equal(-30_000, @savings.reload.balance)
    assert_equal 25_000, @cash.reload.balance
    assert_equal "to cash", counterparts.sole.memo
    assert_equal @cash, split.sub_transactions.find_by!(amount: -25_000).transfer_account

    @history.undo!
    assert_equal 0, @savings.reload.balance
    assert_equal 0, @cash.reload.balance
    assert_equal 0, counterparts.count
  end

  test "editing the child's amount, the parent's date and turning the child back to a category keep one live counterpart" do
    split = create_split([ to_cash(-40_000), groceries(10_000) ])
    first_pair = counterparts.sole
    resplit(split, [ to_cash(-35_000), groceries(5_000) ])
    assert_equal 35_000, counterparts.sole.amount
    assert_equal first_pair.public_id, counterparts.sole.public_id, "an edit keeps the counterpart's id"
    assert_equal 35_000, @cash.reload.balance
    assert_equal(-30_000, @savings.reload.balance)

    yesterday = @today - 1
    Transaction.transaction { @writer.update!(split.reload, { "date" => yesterday.iso8601, "memo" => "moved" }, rebuild_subs: false) }
    assert_equal yesterday, counterparts.sole.date
    assert_equal "moved", counterparts.sole.memo

    resplit(split, [ groceries(-35_000), groceries(5_000) ])
    assert_equal 0, counterparts.count
    assert first_pair.reload.deleted
    assert_equal 0, @cash.reload.balance
    assert_equal(-30_000, @savings.reload.balance)
  end

  test "deleting the split deletes the counterpart and Undo brings both back" do
    split = create_split([ to_cash(-40_000), groceries(10_000) ])
    Transaction.transaction { @writer.destroy!(split) }
    assert_equal 0, @savings.reload.balance
    assert_equal 0, @cash.reload.balance
    assert_equal 0, counterparts.count

    @history.undo!
    assert_equal(-30_000, @savings.reload.balance)
    assert_equal 40_000, @cash.reload.balance
    assert_equal 1, counterparts.count
  end

  test "the counterpart is changed or deleted only through its split; memo and cleared stay editable there" do
    split = create_split([ to_cash(-40_000), groceries(10_000) ])
    pair = counterparts.sole

    error = assert_raises(TransactionWriter::Invalid) { Transaction.transaction { @writer.destroy!(pair) } }
    assert_match(/other side of a split transfer in Savings/, error.message)
    assert_raises(TransactionWriter::Invalid) { Transaction.transaction { @writer.update!(pair, { "amount" => 1_000 }, rebuild_subs: false) } }
    assert_raises(TransactionWriter::Invalid) { Transaction.transaction { @writer.update!(pair, { "date" => (@today - 2).iso8601 }, rebuild_subs: false) } }
    # #437: a transfer between two on-budget accounts has no category, so a
    # supplied one is ignored and is not a change to refuse.
    Transaction.transaction { @writer.update!(pair, { "category_id" => @dining.public_id }, rebuild_subs: false) }
    assert_nil pair.reload.category_id
    assert_raises(TransactionWriter::Invalid) { Transaction.transaction { @writer.update!(pair, { "payee_name" => "Somebody" }, rebuild_subs: false) } }
    assert_raises(TransactionWriter::Invalid) do
      Transaction.transaction { @writer.update!(pair, { "subtransactions" => [ groceries(40_000) ] }, rebuild_subs: true) }
    end
    assert_equal 40_000, pair.reload.amount
    assert_equal 40_000, @cash.reload.balance

    Transaction.transaction { @writer.update!(pair, { "memo" => "seen", "cleared" => "cleared" }, rebuild_subs: false) }
    assert_equal "seen", pair.reload.memo
    assert_equal "cleared", pair.cleared
    assert_equal 40_000, @cash.reload.cleared_balance
    assert_equal split.reload.sub_transactions.find_by!(transfer_account_id: @cash.id).transfer_transaction_id, pair.id
  end

  test "two transfer children each keep their own counterpart, and a third account's child gets a new one" do
    checking = @plan.accounts.create!(name: "Checking", type: "checking")
    split = create_split([ to_cash(-10_000), to_cash(-20_000) ])
    ids = counterparts.order(:amount).pluck(:public_id)
    assert_equal [ 10_000, 20_000 ], counterparts.order(:amount).pluck(:amount)
    resplit(split, [ to_cash(-12_000), { "amount" => -18_000, "transfer_account_id" => checking.public_id } ])
    assert_equal [ 12_000 ], counterparts.pluck(:amount)
    assert_includes ids, counterparts.sole.public_id
    assert_equal [ 18_000 ], checking.transactions.not_deleted.pluck(:amount)
    assert_equal 12_000, @cash.reload.balance
    assert_equal 18_000, checking.reload.balance
    assert_equal(-30_000, @savings.reload.balance)

    @history.undo!
    assert_equal [ 10_000, 20_000 ], counterparts.order(:amount).pluck(:amount)
    assert_equal ids, counterparts.order(:amount).pluck(:public_id)
    assert_equal 0, checking.transactions.not_deleted.count
    assert_equal 30_000, @cash.reload.balance
    assert_equal 0, checking.reload.balance
  end

  test "transfers to card, tracking or the split's own account are refused and nothing is written" do
    card = @plan.accounts.create!(name: "Visa", type: "creditCard")
    tracking = @plan.accounts.create!(name: "House", type: "otherAsset", on_budget: false)
    split = create_split([ groceries(-30_000) ])
    [ card, tracking, @savings ].each do |target|
      error = assert_raises(TransactionWriter::Invalid) do
        resplit(split, [ { "amount" => -30_000, "transfer_account_id" => target.public_id } ])
      end
      assert_match(/split row/, error.message)
    end
    assert_equal [ @groceries.id ], split.reload.sub_transactions.pluck(:category_id)
    assert_equal 0, card.reload.balance
    assert_equal 0, tracking.reload.balance
    assert_equal(-30_000, @savings.reload.balance)
  end
end
