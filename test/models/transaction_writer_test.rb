require "test_helper"

# The shared transaction write path (#60). The API integration tests cover it
# through HTTP; these pin the service itself, which the browser editor uses
# too: plain objects in, balances and activity out, Invalid for bad input.
class TransactionWriterTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email_address: "writer@example.com", password: "password123")
    @plan = @user.budgets.create!(name: "Writer plan")
    @checking = @plan.accounts.create!(name: "Checking", type: "checking")
    @savings = @plan.accounts.create!(name: "Savings", type: "savings")
    group = @plan.category_groups.create!(name: "Everyday")
    @groceries = group.categories.create!(budget: @plan, name: "Groceries")
    @dining = group.categories.create!(budget: @plan, name: "Dining")
    @writer = TransactionWriter.new(@plan)
    @today = Date.current
  end

  def attrs(extra = {})
    { "account_id" => @checking.public_id, "date" => @today.iso8601, "amount" => -25_000 }.merge(extra)
  end

  def activity(category)
    category.month_categories.find_by(month: @today.beginning_of_month)&.activity.to_i
  end

  test "build writes nothing and persist_new applies account and category effects once" do
    transaction = @writer.build(attrs("category_id" => @groceries.public_id))
    assert transaction.new_record?
    assert_equal 0, @checking.reload.balance

    @writer.persist_new!(transaction)
    assert_equal(-25_000, @checking.reload.balance)
    assert_equal(-25_000, activity(@groceries))
  end

  test "update reverses the old effects before applying the new ones" do
    transaction = @writer.persist_new!(@writer.build(attrs("category_id" => @groceries.public_id)))
    Transaction.transaction { @writer.update!(transaction, { "amount" => -10_000, "category_id" => @dining.public_id }, rebuild_subs: true) }

    assert_equal(-10_000, @checking.reload.balance)
    assert_equal 0, activity(@groceries)
    assert_equal(-10_000, activity(@dining))
  end

  test "an invalid update raises, rolls back and leaves balances unchanged" do
    transaction = @writer.persist_new!(@writer.build(attrs("category_id" => @groceries.public_id)))

    error = assert_raises(TransactionWriter::Invalid) do
      Transaction.transaction { @writer.update!(transaction, { "amount" => -1_000, "category_id" => "missing" }, rebuild_subs: true) }
    end
    assert_equal "The category_id is not valid.", error.message
    assert_equal(-25_000, @checking.reload.balance)
    assert_equal(-25_000, activity(@groceries))
  end

  test "destroy reverses the effects and soft deletes the row and its transfer mirror" do
    transaction = @writer.persist_new!(@writer.build(attrs("transfer_account_id" => @savings.public_id)))
    assert_equal 25_000 * -1, @checking.reload.balance
    assert_equal 25_000, @savings.reload.balance

    Transaction.transaction { @writer.destroy!(transaction) }
    assert_equal 0, @checking.reload.balance
    assert_equal 0, @savings.reload.balance
    assert transaction.reload.deleted
    assert transaction.transfer_transaction.deleted
  end

  test "splits must add up to the parent and move only the child categories" do
    error = assert_raises(TransactionWriter::Invalid) do
      @writer.build(attrs("subtransactions" => [ { "amount" => -10_000, "category_id" => @groceries.public_id }, { "amount" => -5_000 } ]))
    end
    assert_equal TransactionWriter::SUB_TOTAL, error.message

    split = @writer.persist_new!(@writer.build(attrs("subtransactions" => [
      { "amount" => -10_000, "category_id" => @groceries.public_id },
      { "amount" => -15_000, "category_id" => @dining.public_id }
    ])))
    assert_equal 2, split.sub_transactions.count
    assert_equal(-25_000, @checking.reload.balance)
    assert_equal(-10_000, activity(@groceries))
    assert_equal(-15_000, activity(@dining))
  end

  test "a regular edit cannot convert a row another editor already split to an on-budget transfer" do
    row = @writer.persist_new!(@writer.build(attrs("category_id" => @groceries.public_id)))
    stale_row = @plan.transactions.find(row.id)
    assert_empty stale_row.sub_transactions.to_a

    Transaction.transaction do
      @writer.update!(row, { "category_id" => nil, "subtransactions" => [
        { "amount" => -10_000, "category_id" => @groceries.public_id },
        { "amount" => -15_000, "category_id" => @dining.public_id }
      ] }, rebuild_subs: true)
    end
    preserved = row.sub_transactions.not_deleted.order(:id).pluck(:public_id, :amount, :category_id)
    assert_equal [ @groceries.id, @dining.id ], preserved.map(&:last)
    knowledge = @plan.reload.server_knowledge
    history = UndoHistory.new(user: @user, budget: @plan, session_key: "register", token: "other-editor")

    error = assert_raises(TransactionWriter::Invalid) do
      Transaction.transaction do
        TransactionWriter.new(@plan, history: history).update!(stale_row,
          { "amount" => -25_000, "memo" => "Not saved", "transfer_account_id" => @savings.public_id }, rebuild_subs: false)
      end
    end
    assert_match(/now a split.*open the split editor/i, error.message)
    assert_equal preserved, row.reload.sub_transactions.not_deleted.order(:id).pluck(:public_id, :amount, :category_id)
    assert_nil row.transfer_account_id
    assert_nil row.memo
    assert_empty @savings.transactions.not_deleted
    assert_equal [ -25_000, 0, -10_000, -15_000 ], [ @checking.reload.balance, @savings.reload.balance, activity(@groceries), activity(@dining) ]
    assert_equal knowledge, @plan.reload.server_knowledge
    assert_empty history.steps
  end

  test "a regular edit can still change an ordinary row into an on-budget transfer" do
    row = @writer.persist_new!(@writer.build(attrs("category_id" => @groceries.public_id)))
    Transaction.transaction { @writer.update!(row, { "transfer_account_id" => @savings.public_id }, rebuild_subs: false) }
    assert_equal @savings.id, row.reload.transfer_account_id
    assert_equal 25_000, row.transfer_transaction.amount
    assert_nil row.category_id
    assert_equal [ -25_000, 25_000, 0 ], [ @checking.reload.balance, @savings.reload.balance, activity(@groceries) ]
  end

  test "dates in the future, bad dates and other plans' accounts are rejected" do
    assert_equal TransactionWriter::FUTURE_DATE, assert_raises(TransactionWriter::Invalid) { @writer.build(attrs("date" => (@today + 1).iso8601)) }.message
    assert_equal TransactionWriter::BAD_DATE, assert_raises(TransactionWriter::Invalid) { @writer.build(attrs("date" => "2026-13-45")) }.message

    other_plan = @user.budgets.create!(name: "Other")
    other_account = other_plan.accounts.create!(name: "Theirs", type: "checking")
    assert_equal "The account_id is not valid.", assert_raises(TransactionWriter::Invalid) { @writer.build(attrs("account_id" => other_account.public_id)) }.message
  end

  test "[engineering] persist_new! never uses the spare counterparts an earlier refused update left behind" do
    lines = ->(memo) { [ { "amount" => -10_000, "transfer_account_id" => @savings.public_id, "memo" => memo }, { "amount" => -5_000, "category_id" => @groceries.public_id } ] }
    first = @writer.persist_new!(@writer.build(attrs("amount" => -15_000, "subtransactions" => lines.("one"))))
    counterpart = SubTransaction.find_by!(transaction_id: first.id, transfer_account_id: @savings.id).transfer_transaction
    @writer.instance_variable_set(:@spare_counterparts, [ counterpart ])
    second = @writer.persist_new!(@writer.build(attrs("amount" => -15_000, "subtransactions" => lines.("two"))))
    other = SubTransaction.find_by!(transaction_id: second.id, transfer_account_id: @savings.id).transfer_transaction
    assert_not_equal counterpart.id, other.id
    assert_equal counterpart.id, SubTransaction.find_by!(transaction_id: first.id, transfer_account_id: @savings.id).transfer_transaction_id
    assert_not counterpart.reload.deleted
    assert_nil @writer.instance_variable_get(:@spare_counterparts)
  end
end
