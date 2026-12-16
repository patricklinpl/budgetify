require "test_helper"
require_relative "scheduled_transaction_next_date_test"

# #61 Enter Now at the model level. [reference T] = the audit's persisted
# vectors (SCHED-01, SCHED-BOUNDARY-01/02). [engineering] = refusals, Undo
# atomicity and stale guards the audit does not pin. Fixtures are synthetic.
class ScheduledEntryTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Scheduled plan")
    @account = @plan.accounts.create!(name: "Checking", type: "checking")
    @category = @plan.categories.not_deleted.where(internal: false, payment_account_id: nil).first
    @history = UndoHistory.new(user: @user, budget: @plan, session_key: "s1", token: "tok")
    @entry = ScheduledEntry.new(@plan, history: @history)
    @today = Date.current
  end

  def schedule(date_next: @today + 30, frequency: "twiceAMonth", amount: -10_000, **extra)
    @plan.scheduled_transactions.create!({ account: @account, date_first: date_next, date_next: date_next, frequency: frequency,
      amount: amount, category: @category, memo: "Rent share" }.merge(extra))
  end

  def balances = @account.reload.then { |a| [ a.cleared_balance, a.uncleared_balance, a.balance ] }

  def counts = [ @plan.transactions.where(deleted: false).count, UndoStep.where(budget: @plan).count ]

  test "a scheduled transaction on its own does not move balances [reference T SCHED-01]" do
    base = balances
    schedule
    assert_equal base, balances
  end

  test "entering creates one uncleared signed transaction dated today and advances the schedule [reference T SCHED-01]" do
    sched = schedule(date_next: Date.new(@today.year + 1, 12, 5))
    base = balances
    transaction = @entry.enter_now!(sched)

    assert_equal 1, @plan.transactions.where(deleted: false).count
    assert_equal [ @today, -10_000, "uncleared", @account.id, @category.id, "Rent share" ],
      [ transaction.date, transaction.amount, transaction.cleared, transaction.account_id, transaction.category_id, transaction.memo ]
    assert_equal Date.new(@today.year + 1, 12, 20), sched.reload.date_next
    assert_equal [ base[0], base[1] - 10_000, base[2] - 10_000 ], balances
  end

  # SCHED-03: the audit's twiceAMonth table as persisted end-to-end vectors.
  # Each input is a real schedule's persisted date_next; entering posts one
  # transaction and advances the row to the expected next date. 2026-12-20 and
  # 2027-02-15 are the audit's observed persisted vectors [reference T]; the
  # other 12 are its client-helper vectors [reference C], verified here end to
  # end. Time travels to the audit date (2026-11-23) so every input is
  # future-dated, as the vectors were captured.
  ScheduledTransactionNextDateTest::VECTORS.each do |from, to|
    test "persisted twiceAMonth schedule #{from} advances to #{to} when entered [SCHED-03]" do
      travel_to Date.new(2026, 11, 23) do
        sched = schedule(date_next: Date.parse(from))
        assert_difference -> { @plan.transactions.where(deleted: false).count }, 1 do
          @entry.enter_now!(sched)
        end
        assert_equal Date.parse(to), sched.reload.date_next
      end
    end
  end

  test "entering on a cash account marks the posting cleared; other accounts stay uncleared [reference: YNAB support doc, Scheduled Transactions: A Guide]" do
    cash = @plan.accounts.create!(name: "Wallet", type: "cash")
    on_cash = @entry.enter_now!(schedule(account: cash))
    assert_equal "cleared", on_cash.cleared
    on_checking = @entry.enter_now!(schedule)
    assert_equal "uncleared", on_checking.cleared
  end

  test "a duplicate advances alone and the original keeps its date [reference T SCHED-BOUNDARY-01]" do
    first = Date.new(@today.year + 1, 12, 20)
    original = schedule(date_next: first)
    duplicate = schedule(date_next: first)
    @entry.enter_now!(duplicate)
    assert_equal Date.new(@today.year + 2, 1, 5), duplicate.reload.date_next
    assert_equal first, original.reload.date_next
    assert_equal 1, @plan.transactions.where(deleted: false).count
  end

  test "Feb 15 advances to Feb 28 [reference T SCHED-BOUNDARY-02]" do
    year = @today.year + 2
    year += 1 until !Date.leap?(year)
    sched = schedule(date_next: Date.new(year, 2, 15))
    @entry.enter_now!(sched)
    assert_equal Date.new(year, 2, 28), sched.reload.date_next
  end

  # The first two advances are [reference] from the committed Enter Now
  # recordings for a Jan 31 schedule; Mar 16 and Mar 31 are [inferred] from
  # the same anchored rule.
  test "entering a Jan 31 twiceAMonth schedule keeps its two days through February [reference, inferred]" do
    travel_to Date.new(2026, 12, 15) do
      first = Date.new(2027, 1, 31)
      sched = schedule(date_first: first, date_next: first)

      [ Date.new(2027, 2, 16), Date.new(2027, 2, 28), Date.new(2027, 3, 16), Date.new(2027, 3, 31) ].each do |expected|
        assert_difference -> { @plan.transactions.where(deleted: false).count }, 1 do
          @entry.enter_now!(sched)
        end
        assert_equal expected, sched.reload.date_next
      end
      assert_equal(-40_000, @account.reload.balance)
    end
  end

  test "one Undo restores the schedule date and removes the transaction; Redo reapplies both [engineering]" do
    first = Date.new(@today.year + 1, 12, 5)
    sched = schedule(date_next: first)
    base = balances
    @entry.enter_now!(sched)
    after = balances

    @history.undo!
    assert_equal first, sched.reload.date_next
    assert_equal 0, @plan.transactions.where(deleted: false).count
    assert_equal base, balances

    @history.redo!
    assert_equal Date.new(@today.year + 1, 12, 20), sched.reload.date_next
    assert_equal 1, @plan.transactions.where(deleted: false).count
    assert_equal after, balances
  end

  test "Undo refuses and changes nothing when any guarded schedule field changed after entry [engineering]" do
    other_account = @plan.accounts.create!(name: "Savings", type: "savings")
    other_category = @plan.categories.not_deleted.where(internal: false, payment_account_id: nil).where.not(id: @category.id).first
    payee = @plan.payees.create!(name: "Landlord")
    { date_next: Date.current + 400, amount: -5_000, memo: "Changed", frequency: "monthly", deleted: true,
      account_id: other_account.id, transfer_account_id: other_account.id, payee_id: payee.id, category_id: other_category.id, flag_color: "red" }.each do |field, value|
      sched = schedule(date_next: Date.new(@today.year + 1, 11, 3))
      @entry.enter_now!(sched)
      sched.update!(field => value)
      state = [ balances, sched.reload.attributes.slice("date_next", "amount"), counts ]
      error = assert_raises(UndoHistory::Refused, "#{field} should make undo stale") { @history.undo! }
      assert_equal UndoHistory::STALE, error.message
      assert_equal state, [ balances, sched.reload.attributes.slice("date_next", "amount"), counts ]
      UndoStep.where(budget: @plan).delete_all
      @plan.scheduled_transactions.delete_all
      @plan.transactions.update_all(deleted: true)
      @account.update_columns(cleared_balance: 0, uncleared_balance: 0, balance: 0)
    end
  end

  test "eligibility is judged on the locked row, not on a copy loaded before a concurrent change [engineering]" do
    { deleted: true, date_next: @today }.each do |field, value|
      sched = schedule
      stale_copy = ScheduledTransaction.find(sched.id)
      ScheduledTransaction.where(id: sched.id).update_all(field => value)
      state = [ balances, counts ]
      assert_raises(ScheduledEntry::Unsupported, "#{field} changed after load must be refused") { @entry.enter_now!(stale_copy) }
      assert_equal state, [ balances, counts ]
      assert_equal value, ScheduledTransaction.find(sched.id)[field]
    end

    split = schedule
    stale_copy = ScheduledTransaction.find(split.id)
    split.scheduled_sub_transactions.create!(amount: -10_000)
    assert_raises(ScheduledEntry::Unsupported) { @entry.enter_now!(stale_copy) }
    assert_equal 0, @plan.transactions.where(deleted: false).count
  end

  test "Undo refuses when the entered transaction was deleted afterwards [engineering]" do
    sched = schedule
    transaction = @entry.enter_now!(sched)
    Transaction.transaction { TransactionWriter.new(@plan).destroy!(transaction) }
    date = sched.reload.date_next
    assert_raises(UndoHistory::Refused) { @history.undo! }
    assert_equal date, sched.reload.date_next
  end

  test "a failure after the transaction is saved rolls back everything and reloads the schedule [engineering]" do
    first = Date.current + 30
    sched = schedule(date_next: first)
    base = balances
    counts_before = counts
    failing = Object.new
    failing.define_singleton_method(:record!) { |**| raise "forced failure after persist" }

    assert_raises(RuntimeError) { ScheduledEntry.new(@plan, history: failing).enter_now!(sched) }
    assert_equal counts_before, counts
    assert_equal base, balances
    assert_equal first, sched.date_next, "the in-memory schedule is reloaded"
    assert_equal first, sched.reload.date_next
  end

  test "unsupported schedules raise before any write [engineering]" do
    other_plan = PlanLifecycle.create_plan(users(:two), name: "Other plan")
    other_account = other_plan.accounts.create!(name: "Other", type: "checking")
    gone = @plan.accounts.create!(name: "Old savings", type: "savings")
    to_deleted_account = schedule(transfer_account: gone, payee: gone.transfer_payee, category: nil)
    gone.update!(deleted: true)
    cases = {
      "due today" => schedule(date_next: @today),
      "past due" => schedule(date_next: @today - 3),
      "transfer to a deleted account" => to_deleted_account,
      "deleted" => schedule(deleted: true),
      "other plan" => other_plan.scheduled_transactions.create!(account: other_account, date_first: @today + 9, date_next: @today + 9, frequency: "twiceAMonth", amount: -1_000)
    }
    split = schedule
    split.scheduled_sub_transactions.create!(amount: -10_000)
    cases["split"] = split

    cases.each do |label, sched|
      before = [ counts, balances, sched.reload.date_next ]
      assert_raises(ScheduledEntry::Unsupported, label) { @entry.enter_now!(sched) }
      assert_equal before, [ counts, balances, sched.reload.date_next ], label
    end
  end

  # Frequency smoke matrix, 2026-11-23: "Never | No retained scheduled row,
  # one-time occurrence only". A future Never record sat in the list before
  # Enter Now, disappeared when entered, and Undo restored it.
  test "a never schedule posts its one occurrence and leaves the list; Undo restores it [reference T]" do
    sched = schedule(date_next: Date.new(@today.year + 1, 12, 20), frequency: "never")
    base = balances
    transaction = @entry.enter_now!(sched)

    assert_equal [ @today, -10_000, "uncleared" ], [ transaction.date, transaction.amount, transaction.cleared ]
    assert_equal 1, @plan.transactions.where(deleted: false).count
    assert sched.reload.deleted, "no retained scheduled row"
    assert_equal Date.new(@today.year + 1, 12, 20), sched.date_next
    assert_equal [ base[0], base[1] - 10_000, base[2] - 10_000 ], balances
    assert_empty @plan.scheduled_transactions.not_deleted

    @history.undo!
    assert_not sched.reload.deleted
    assert_equal Date.new(@today.year + 1, 12, 20), sched.date_next
    assert_equal 0, @plan.transactions.where(deleted: false).count
    assert_equal base, balances

    @history.redo!
    assert sched.reload.deleted
    assert_equal 1, @plan.transactions.where(deleted: false).count
  end

  test "a replayed Enter Now on an entered never schedule is refused and changes nothing [engineering]" do
    sched = schedule(frequency: "never")
    shown = sched.date_next.iso8601
    @entry.enter_now!(sched, expected: shown)
    state = [ counts, balances ]
    error = assert_raises(ScheduledEntry::Unsupported) { @entry.enter_now!(sched, expected: shown) }
    assert_equal ScheduledEntry::ALREADY_GONE, error.message
    assert_equal state, [ counts, balances ]
  end

  # Scheduled internal transfer, 2026-11-23: Enter Now creates one Cash
  # outflow 10 and the Savings inflow 10, both uncleared, and the retained
  # schedule advances Dec 20 -> Jan 5. Undo removes the pair and restores it.
  test "a transfer schedule posts the transfer and its counterpart and advances [reference T]" do
    savings = @plan.accounts.create!(name: "Savings", type: "savings")
    dec20 = Date.new(@today.year + 1, 12, 20)
    sched = schedule(date_next: dec20, transfer_account: savings, payee: savings.transfer_payee, category: nil)
    savings_base = savings.reload.then { |a| [ a.cleared_balance, a.uncleared_balance, a.balance ] }

    transaction = @entry.enter_now!(sched)
    pair = transaction.reload.transfer_transaction
    assert_equal [ @today, -10_000, "uncleared", savings.id, nil ],
      [ transaction.date, transaction.amount, transaction.cleared, transaction.transfer_account_id, transaction.category_id ]
    assert_equal [ savings.id, @today, 10_000, "uncleared", @account.id, transaction.id ],
      [ pair.account_id, pair.date, pair.amount, pair.cleared, pair.transfer_account_id, pair.transfer_transaction_id ]
    assert_equal 2, @plan.transactions.where(deleted: false).count
    assert_equal Date.new(@today.year + 2, 1, 5), sched.reload.date_next
    assert_equal [ 0, -10_000, -10_000 ], balances
    assert_equal [ savings_base[0], savings_base[1] + 10_000, savings_base[2] + 10_000 ],
      savings.reload.then { |a| [ a.cleared_balance, a.uncleared_balance, a.balance ] }

    @history.undo!
    assert transaction.reload.deleted
    assert pair.reload.deleted
    assert_equal dec20, sched.reload.date_next
    assert_equal [ 0, 0, 0 ], balances
    assert_equal savings_base, savings.reload.then { |a| [ a.cleared_balance, a.uncleared_balance, a.balance ] }

    @history.redo!
    assert_not transaction.reload.deleted
    assert_not pair.reload.deleted
    assert_equal Date.new(@today.year + 2, 1, 5), sched.reload.date_next
    assert_equal [ 0, -10_000, -10_000 ], balances
  end

  test "a never transfer schedule posts the pair once and leaves the list [engineering: both T shapes together]" do
    savings = @plan.accounts.create!(name: "Savings", type: "savings")
    sched = schedule(frequency: "never", transfer_account: savings, payee: savings.transfer_payee, category: nil)
    transaction = @entry.enter_now!(sched)
    assert transaction.reload.transfer_transaction
    assert sched.reload.deleted
    assert_equal 2, @plan.transactions.where(deleted: false).count
  end

  test "history steps without a schedule section still undo as before [engineering]" do
    writer = TransactionWriter.new(@plan, history: @history)
    Transaction.transaction { writer.persist_new!(writer.build({ "account_id" => @account.public_id, "date" => @today.iso8601, "amount" => -1_000, "cleared" => "uncleared" })) }
    @history.undo!
    assert_equal 0, @plan.transactions.where(deleted: false).count
  end

  # SCHED-04 [reference, observed 2026-11-29]: Enter Now steps the anchored
  # cadence for every repeating frequency; Monthly anchored Jan 31 went to
  # Feb 28 then Mar 31 (month-end intent kept, no drift).
  { "monthly" => [ Date.new(2027, 1, 31), Date.new(2027, 2, 28), Date.new(2027, 3, 31) ],
    "daily" => [ Date.new(2027, 1, 31), Date.new(2027, 2, 1), Date.new(2027, 2, 2) ],
    "weekly" => [ Date.new(2027, 1, 31), Date.new(2027, 2, 7), Date.new(2027, 2, 14) ],
    "everyOtherWeek" => [ Date.new(2027, 1, 31), Date.new(2027, 2, 14), Date.new(2027, 2, 28) ],
    "every4Weeks" => [ Date.new(2027, 1, 31), Date.new(2027, 2, 28), Date.new(2027, 3, 28) ],
    "everyOtherMonth" => [ Date.new(2027, 1, 31), Date.new(2027, 3, 31), Date.new(2027, 5, 31) ],
    "every3Months" => [ Date.new(2027, 1, 31), Date.new(2027, 4, 30), Date.new(2027, 7, 31) ],
    "every4Months" => [ Date.new(2027, 1, 31), Date.new(2027, 5, 31), Date.new(2027, 9, 30) ],
    "twiceAYear" => [ Date.new(2027, 1, 31), Date.new(2027, 7, 31), Date.new(2028, 1, 31) ],
    "yearly" => [ Date.new(2027, 1, 31), Date.new(2028, 1, 31), Date.new(2029, 1, 31) ],
    "everyOtherYear" => [ Date.new(2027, 1, 31), Date.new(2029, 1, 31), Date.new(2031, 1, 31) ],
    "monthly (15th anchor)" => [ Date.new(2027, 1, 15), Date.new(2027, 2, 15), Date.new(2027, 3, 15) ],
    "yearly (Feb 29 anchor, [engineering] clamp, not observed)" => [ Date.new(2028, 2, 29), Date.new(2029, 2, 28), Date.new(2030, 2, 28) ] }.each do |frequency, (first, second, third)|
    test "#{frequency} schedule advances along its anchored cadence when entered twice [SCHED-04]" do
      sched = schedule(frequency: frequency.split(" ").first, date_first: first, date_next: first)
      [ second, third ].each do |expected|
        assert_difference -> { counts.first }, 1 do
          @entry.enter_now!(sched, on: @today)
        end
        assert_equal expected, sched.reload.date_next, "#{frequency} -> #{expected}"
      end
    end
  end
end
