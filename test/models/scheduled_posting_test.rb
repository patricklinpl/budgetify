require "test_helper"

# Automatic posting of due scheduled transactions (#398). [reference] = seen in
# the committed YNAB recordings, [inferred] = fits them, [engineering] = our
# choice. Fixtures are synthetic.
class ScheduledPostingTest < ActiveSupport::TestCase
  TODAY = Date.new(2026, 12, 15)

  setup do
    travel_to TODAY
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Posting plan")
    @account = @plan.accounts.create!(name: "Checking", type: "checking")
    @category = @plan.categories.not_deleted.where(internal: false, payment_account_id: nil).first
    @history = UndoHistory.new(user: @user, budget: @plan, session_key: "s1", token: "tok")
  end

  def schedule(date_next: TODAY, frequency: "monthly", **extra)
    @plan.scheduled_transactions.create!({ account: @account, date_first: date_next, date_next: date_next, frequency: frequency,
      amount: -10_000, category: @category, memo: "Rent share" }.merge(extra))
  end

  def rows = @plan.transactions.not_deleted
  def balances(account = @account) = account.reload.then { |a| [ a.cleared_balance, a.uncleared_balance, a.balance ] }

  test "a schedule due today posts one unapproved row and moves to its next date [reference]" do
    sched = schedule
    ScheduledPosting.run!

    row = rows.sole
    assert_equal [ TODAY, -10_000, "uncleared", false, @category.id, "Rent share" ],
      [ row.date, row.amount, row.cleared, row.approved, row.category_id, row.memo ]
    assert_equal Date.new(2027, 1, 15), sched.reload.date_next
    assert_not sched.deleted
  end

  test "a schedule overdue by one day is dated its own date, not today [reference]" do
    sched = schedule(date_next: TODAY - 1)
    ScheduledPosting.run!
    assert_equal TODAY - 1, rows.sole.date
    assert_equal Date.new(2027, 1, 14), sched.reload.date_next
  end

  test "a schedule dated tomorrow is left alone [engineering]" do
    sched = schedule(date_next: TODAY + 1)
    ScheduledPosting.run!
    assert_empty rows
    assert_equal TODAY + 1, sched.reload.date_next
  end

  test "three missed monthly dates post one row and the schedule moves past today [reference for Nov 1 recorded Dec 15; inferred for downtime]" do
    sched = schedule(date_next: Date.new(2026, 10, 1))
    ScheduledPosting.run!
    assert_equal [ Date.new(2026, 10, 1) ], rows.pluck(:date)
    assert_equal Date.new(2027, 1, 1), sched.reload.date_next

    ScheduledPosting.run!
    assert_equal 1, rows.count
  end

  test "the recorded case: first date Nov 1, run on Dec 15 [reference]" do
    sched = schedule(date_next: Date.new(2026, 11, 1))
    ScheduledPosting.run!
    assert_equal [ Date.new(2026, 11, 1) ], rows.pluck(:date)
    assert_equal Date.new(2027, 1, 1), sched.reload.date_next
  end

  (ScheduledTransaction::FREQUENCIES - %w[never]).each do |frequency|
    test "an overdue #{frequency} schedule moves to its first occurrence after today [inferred]" do
      first = Date.new(2022, 1, 31)
      sched = schedule(date_next: first, frequency: frequency)
      ScheduledPosting.run!

      occurrences = (0..).lazy.map { |i| ScheduledTransaction.occurrence(first, frequency, i) }
      assert_equal occurrences.find { |date| date > TODAY }, sched.reload.date_next
      assert_equal [ first ], rows.pluck(:date)
    end
  end

  test "a never schedule posts once and is soft-deleted [engineering, as Enter Now]" do
    sched = schedule(frequency: "never", date_next: TODAY - 3)
    2.times { ScheduledPosting.run! }
    assert_equal [ TODAY - 3 ], rows.pluck(:date)
    assert sched.reload.deleted
  end

  test "a transfer posts both sides [engineering]" do
    savings = @plan.accounts.create!(name: "Savings", type: "savings")
    schedule(transfer_account: savings, payee: savings.transfer_payee, category: nil)
    ScheduledPosting.run!

    row = rows.find_by!(account_id: @account.id)
    pair = row.transfer_transaction
    assert_equal [ savings.id, TODAY, 10_000, false ], [ pair.account_id, pair.date, pair.amount, pair.approved ]
    assert_equal 2, rows.count
    assert_equal [ 0, -10_000, -10_000 ], balances
    assert_equal [ 0, 10_000, 10_000 ], balances(savings)
  end

  test "a posting on a cash account is cleared [reference: YNAB support doc]" do
    cash = @plan.accounts.create!(name: "Wallet", type: "cash")
    schedule(account: cash)
    ScheduledPosting.run!
    assert_equal "cleared", rows.sole.cleared
  end

  %i[closed deleted].each do |state|
    test "a schedule on a #{state} account is left as it is [engineering]" do
      sched = schedule
      @account.update!(state => true)
      before = sched.reload.attributes
      ScheduledPosting.run!
      assert_empty rows
      assert_equal before, sched.reload.attributes
    end

    test "a transfer schedule to a #{state} account is left as it is [engineering]" do
      savings = @plan.accounts.create!(name: "Savings", type: "savings")
      sched = schedule(transfer_account: savings, payee: savings.transfer_payee, category: nil)
      savings.update!(state => true)
      before = sched.reload.attributes
      ScheduledPosting.run!
      assert_empty rows
      assert_equal before, sched.reload.attributes
    end
  end

  test "unbalanced split, deleted and deleted-plan schedules are left as they are [engineering]" do
    split = schedule
    split.scheduled_sub_transactions.create!(amount: -4_000, category: @category)
    schedule(deleted: true)
    gone = PlanLifecycle.create_plan(@user, name: "Gone plan")
    gone_sched = gone.scheduled_transactions.create!(account: gone.accounts.create!(name: "Checking", type: "checking"), date_first: TODAY, date_next: TODAY, frequency: "monthly", amount: -1_000)
    gone.update!(deleted: true)

    ScheduledPosting.run!
    assert_empty rows
    assert_empty gone.transactions.not_deleted
    assert_equal TODAY, split.reload.date_next
    assert_equal TODAY, gone_sched.reload.date_next
  end

  test "running twice posts nothing extra [engineering]" do
    schedule
    ScheduledPosting.run!
    state = [ rows.count, balances ]
    PostDueSchedulesJob.perform_now
    assert_equal state, [ rows.count, balances ]
  end

  test "a second run holding a stale list of due ids sees the moved date [engineering]" do
    sched = schedule(frequency: "daily", date_next: TODAY - 5)
    slow = ScheduledPosting.new(TODAY)
    stale = slow.send(:due_ids)
    assert_equal [ sched.id ], stale
    ScheduledPosting.run!
    slow.define_singleton_method(:due_ids) { stale }
    slow.run!

    assert_equal [ TODAY - 5 ], rows.pluck(:date)
    assert_equal TODAY + 1, sched.reload.date_next
  end

  test "a failing schedule is rolled back, logged by id only, and does not stop the next [engineering]" do
    bad = schedule(date_next: TODAY - 2, memo: "secret memo")
    bad.update_columns(category_id: @plan.categories.create!(category_group: @category.category_group, name: "Private name", deleted: true).id)
    good = schedule
    before = bad.reload.attributes
    log = StringIO.new
    original = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(log)
    begin
      ScheduledPosting.run!
    ensure
      Rails.logger = original
    end

    assert_equal [ TODAY ], rows.pluck(:date)
    assert_equal before, bad.reload.attributes
    assert_equal Date.new(2027, 1, 15), good.reload.date_next
    assert_includes log.string, "scheduled transaction #{bad.id} was not posted (TransactionWriter::Invalid)"
    assert_no_match(/Private name|secret memo|10000/, log.string)
  end

  test "a failure after the row is saved rolls the row back [engineering]" do
    sched = schedule
    ScheduledTransaction.class_eval do
      alias_method :__update_for_test, :update!
      define_method(:update!) { |*args| raise "forced" }
    end
    begin
      ScheduledPosting.run!
    ensure
      ScheduledTransaction.class_eval do
        alias_method :update!, :__update_for_test
        remove_method :__update_for_test
      end
    end
    assert_empty rows
    assert_equal [ 0, 0, 0 ], balances
    assert_equal TODAY, sched.reload.date_next
  end

  # The same row entered by hand is the oracle for every derived figure.
  def api_row(row) = TransactionSerializer.detail_as_json(row.reload).except(:id)

  test "balances, category activity, Ready to Assign and the v1 row match a manual entry of the same row [engineering]" do
    income = @plan.categories.not_deleted.where(internal: true).detect { |c| c.name.match?(/Ready to Assign/) }
    [ [ @category, -10_000 ], [ income, 25_000 ] ].each do |category, amount|
      assert category
      figures = lambda do |plan_account|
        month = category.reload.month_categories.find_by(month: TODAY.beginning_of_month)
        [ balances(plan_account), month&.activity.to_i, MonthSerializer.new(@plan.reload, TODAY.beginning_of_month).as_json.fetch(:to_be_budgeted) ]
      end
      writer = TransactionWriter.new(@plan)
      manual = Transaction.transaction do
        writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => TODAY.iso8601, "amount" => amount,
          "category_id" => category.public_id, "memo" => "Same row", "cleared" => "uncleared", "approved" => false))
      end
      expected = figures.call(@account)
      expected_row = api_row(manual)
      Transaction.transaction { writer.destroy!(manual) }

      schedule(amount: amount, category: category, memo: "Same row")
      ScheduledPosting.run!
      posted = rows.sole
      assert_equal expected, figures.call(@account), category.name
      assert_equal expected_row, api_row(posted)
      Transaction.transaction { writer.destroy!(posted) }
    end
  end

  test "Enter Now on a schedule due today posts dated today's date_next, with an Undo step [engineering]" do
    sched = schedule
    ScheduledEntry.new(@plan, history: @history).enter_now!(sched, expected: TODAY.iso8601)
    assert_equal TODAY, rows.sole.date
    assert_equal Date.new(2027, 1, 15), sched.reload.date_next

    @history.undo!
    assert_empty rows
    assert_equal TODAY, sched.reload.date_next
    assert_equal [ 0, 0, 0 ], balances
  end

  test "Enter Now on an overdue schedule posts dated date_next and skips the missed dates; Undo and Redo [engineering]" do
    due = Date.new(2026, 10, 1)
    sched = schedule(date_next: due)
    ScheduledEntry.new(@plan, history: @history).enter_now!(sched, expected: due.iso8601)
    assert_equal [ due ], rows.pluck(:date)
    assert_equal Date.new(2027, 1, 1), sched.reload.date_next

    @history.undo!
    assert_empty rows
    assert_equal due, sched.reload.date_next
    @history.redo!
    assert_equal [ due ], rows.pluck(:date)
    assert_equal Date.new(2027, 1, 1), sched.reload.date_next
  end

  test "Enter Now on an overdue schedule still checks the date the caller was shown [engineering]" do
    sched = schedule(date_next: TODAY - 2)
    stale = ScheduledTransaction.find(sched.id)
    ScheduledPosting.run!
    assert_raises(ScheduledEntry::Unsupported) { ScheduledEntry.new(@plan, history: @history).enter_now!(stale, expected: (TODAY - 2).iso8601) }
    assert_equal 1, rows.count
  end

  test "an automatic posting records no Undo step, and an unrelated earlier step still undoes [engineering]" do
    writer = TransactionWriter.new(@plan, history: @history)
    Transaction.transaction { writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => TODAY.iso8601, "amount" => -1_000, "category_id" => @category.public_id, "cleared" => "uncleared")) }
    schedule
    assert_no_difference -> { UndoStep.where(budget: @plan).count } do
      ScheduledPosting.run!
    end

    @history.undo!
    assert_equal [ -10_000 ], rows.pluck(:amount)
    assert_equal [ 0, -10_000, -10_000 ], balances
  end

  test "an earlier Undo step on a schedule that was since posted is refused cleanly [engineering]" do
    sched = schedule(date_next: TODAY + 10)
    ScheduledEntry.new(@plan, history: @history).enter_now!(sched)
    travel_to Date.new(2027, 2, 1)
    ScheduledPosting.run!
    state = [ rows.count, balances, sched.reload.date_next ]
    assert_equal 2, rows.count

    error = assert_raises(UndoHistory::Refused) { @history.undo! }
    assert_equal UndoHistory::STALE, error.message
    assert_equal state, [ rows.count, balances, sched.reload.date_next ]
  end
end
