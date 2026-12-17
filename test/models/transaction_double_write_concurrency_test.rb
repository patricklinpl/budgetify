require "test_helper"

# #472 Two writes to one transaction at the same moment, on two real
# connections, on the file test database. [engineering] Not transactional:
# each thread needs its own connection and must see the other's commits.
# Synthetic data.
#
# Every run makes the race happen: each thread looks its row up the way a
# controller does (before any database transaction), then both wait until
# both have looked. On the old code both then reverse the same amount. The
# outcome never depends on which thread finishes or reports first:
#  - `ordered` runs one action to the end before the other starts, so the
#    order of the writes is fixed and both orders are tested;
#  - the concurrent runs release both at once and only assert what holds in
#    either order.
# After every run the stored figures must equal a fresh sum of the live rows.
class TransactionDoubleWriteConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  WAIT = 5 # seconds, the longest any thread waits for the other

  setup do
    @user = User.create!(email_address: "double-write@example.com", password: "password123")
    @plan = PlanLifecycle.create_plan(@user, name: "Race plan")
    @checking = @plan.accounts.create!(name: "Checking", type: "checking", balance: 0)
    @savings = @plan.accounts.create!(name: "Savings", type: "savings", balance: 0)
    @card = @plan.accounts.create!(name: "Card", type: "creditCard", balance: 0)
    group = @plan.category_groups.create!(name: "Bills")
    @rent = group.categories.create!(budget: @plan, name: "Rent")
    @food = group.categories.create!(budget: @plan, name: "Food")
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Car loan", "type" => "autoLoan", "balance" => -500_000, "interest_rate" => 6, "minimum_payment" => 20_000 })
    @inflow = @plan.categories.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
    income = TransactionWriter.new(@plan).persist_new!(TransactionWriter.new(@plan).build(
      "account_id" => @checking.public_id, "date" => Date.current.iso8601, "amount" => 900_000, "category_id" => @inflow.public_id
    ))
    assert_predicate income, :persisted?
  end

  teardown do
    # Rows point at each other (transfer mirrors, split lines, undo steps), so
    # they go before the plan does.
    if @plan
      Transaction.where(budget_id: @plan.id).update_all(transfer_transaction_id: nil)
      SubTransaction.where(transaction_id: Transaction.where(budget_id: @plan.id).select(:id)).delete_all
      Transaction.where(budget_id: @plan.id).delete_all
    end
    User.find_by(id: @user&.id)&.destroy!
  end

  # name => the two rows (ids) the two requests look up.
  SCENARIOS = {
    "cash expense" => :cash,
    "split" => :split,
    "transfer, source side" => :transfer_source,
    "transfer, other side" => :transfer_mirror,
    "card purchase" => :card,
    "loan payment" => :loan
  }.freeze

  SCENARIOS.each do |name, kind|
    test "#{name}: two deletes at once, one wins and the other is refused" do
      row = build(kind)
      results = race(delete(row.id), delete(row.id))

      assert_equal %i[gone ok], results.sort
      assert_live_figures
      assert_predicate stored(row.id), :deleted
    end

    test "#{name}: an edit and then a delete from a stale lookup both apply once" do
      row = build(kind)
      results = race(edit(row.id), delete(row.id), ordered: true)

      assert_equal %i[ok ok], results
      assert_live_figures
      assert_predicate stored(row.id), :deleted
    end

    test "#{name}: a delete and then an edit from a stale lookup, the edit is refused and writes nothing" do
      row = build(kind)
      results = race(delete(row.id), edit(row.id), ordered: true)

      assert_equal %i[ok gone], results
      assert_live_figures
      assert_predicate stored(row.id), :deleted
    end

    test "#{name}: an edit and a delete at once leave the figures equal to the live rows" do
      row = build(kind)
      results = race(edit(row.id), delete(row.id))

      assert_includes results, :ok
      assert_operator results.count(:gone), :<=, 1
      assert_live_figures
      assert_predicate stored(row.id), :deleted
    end
  end

  test "the two sides of a transfer deleted at once: one wins and the other is refused" do
    source = build(:transfer_source)
    mirror = source.transfer_transaction
    results = race(delete(source.id), delete(mirror.id))

    assert_equal %i[gone ok], results.sort
    assert_live_figures
    assert_equal [ true, true ], [ source, mirror ].map { |row| stored(row.id).deleted }
  end

  test "a row that is not deleted is not refused" do
    row = build(:cash)
    assert_equal %i[ok], race(edit(row.id))
    assert_equal(-20_000, stored(row.id).amount)
    assert_live_figures
  end

  private
    # The row as stored now, past the query cache.
    def stored(id) = Transaction.uncached { Transaction.find(id) }

    def writer = TransactionWriter.new(@plan)

    def build(kind)
      base = { "account_id" => @checking.public_id, "date" => Date.current.iso8601, "amount" => -10_000 }
      row = case kind
      when :cash then writer.persist_new!(writer.build(base.merge("category_id" => @rent.public_id)))
      when :split
        writer.persist_new!(writer.build(base.merge("amount" => -30_000, "subtransactions" => [
          { "amount" => -10_000, "category_id" => @rent.public_id }, { "amount" => -20_000, "category_id" => @food.public_id }
        ])))
      when :transfer_source, :transfer_mirror
        writer.persist_new!(writer.build(base.merge("amount" => -20_000, "transfer_account_id" => @savings.public_id)))
      when :card then writer.persist_new!(writer.build(base.merge("account_id" => @card.public_id, "category_id" => @food.public_id)))
      when :loan then @loan.record_loan_payment!(from_account: @checking, amount: 20_000, date: Date.current)
      end
      kind == :transfer_mirror ? row.transfer_transaction : row
    end

    def delete(id)
      [ id, ->(row) { Transaction.transaction { writer.destroy!(row) } } ]
    end

    def edit(id)
      action = lambda do |row|
        changes = row.sub_transactions.not_deleted.any? ? { "memo" => "edited" } : { "amount" => row.amount * 2, "memo" => "edited" }
        Transaction.transaction { writer.update!(row, changes, rebuild_subs: false) }
      end
      [ id, action ]
    end

    # Runs each [id, action] on its own connection and returns what each did,
    # in the order the actions were given: :ok or :gone.
    def race(*requests, ordered: false)
      state = { mutex: Mutex.new, cv: ConditionVariable.new, looked: 0, first_done: false }
      threads = requests.each_with_index.map do |(id, action), index|
        Thread.new do
          # The query cache is on for a request, which is why the writer reads past it.
          ActiveRecord::Base.connection_pool.with_connection { ActiveRecord::Base.cache do
            row = Transaction.find(id) # the controller's lookup, before any database transaction
            state[:mutex].synchronize { state[:looked] += 1 }
            wait_until(state) { state[:looked] >= requests.size }
            wait_until(state) { state[:first_done] } if ordered && index.positive?
            begin
              action.call(row)
              :ok
            rescue TransactionWriter::Gone
              :gone
            ensure
              state[:mutex].synchronize { state[:first_done] = true } if index.zero?
            end
          end }
        end
      end
      threads.map(&:value)
    end

    # Waits, for at most WAIT seconds, until the block is true. The block runs
    # under the mutex.
    def wait_until(state)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + WAIT
      loop do
        return if state[:mutex].synchronize { yield }
        raise "timed out waiting for the other request" if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline

        sleep 0.01
      end
    end

    # The stored balances, category activity, card payment amounts and Ready
    # to Assign equal what the live rows add up to.
    def assert_live_figures
      Account.uncached do
        @plan.accounts.reload.each do |account|
          live = Transaction.where(account_id: account.id, deleted: false)
          assert_equal [ live.sum(:amount), live.where.not(cleared: "uncleared").sum(:amount), live.where(cleared: "uncleared").sum(:amount) ],
            [ account.balance, account.cleared_balance, account.uncleared_balance ], "balances of #{account.name}"
        end
        stored = figures
        assert_equal fresh_activity, stored[:activity], "category activity"
        rebuilt = rebuilt_figures
        assert_equal rebuilt[:ready_to_assign], stored[:ready_to_assign], "Ready to Assign"
        assert_equal rebuilt[:card_payments], stored[:card_payments], "card payment amounts"
      end
    end

    def figures
      month = Date.current.beginning_of_month
      funding = CreditCardFunding.new(@plan)
      {
        activity: MonthCategory.where(category_id: @plan.categories.select(:id)).where.not(activity: 0).or(MonthCategory.where(category_id: @plan.categories.select(:id)).where.not(credit_activity: 0))
          .to_h { |mc| [ [ mc.category_id, mc.month ], [ mc.activity.to_i, mc.credit_activity.to_i ] ] },
        ready_to_assign: MonthSerializer.new(@plan, month).as_json.fetch(:to_be_budgeted),
        card_payments: @plan.accounts.where(type: Account::CREDIT_TYPES).to_h { |a| [ a.id, funding.payment_activity(a.id, month) ] }
      }
    end

    # Category activity from the live rows: a row's own category when it has
    # no split lines, otherwise its lines'. Zero rows are left out.
    def fresh_activity
      fresh = Hash.new { |hash, key| hash[key] = [ 0, 0 ] }
      Transaction.where(budget_id: @plan.id, deleted: false).includes(:account, :sub_transactions).each do |row|
        lines = row.sub_transactions.reject(&:deleted)
        entries = lines.any? ? lines.map { |line| [ line.category_id, line.amount.to_i ] } : [ [ row.category_id, row.amount.to_i ] ]
        entries.each do |category_id, amount|
          next if category_id.nil?

          fresh[[ category_id, row.month ]][0] += amount
          fresh[[ category_id, row.month ]][1] += amount if row.account.credit?
        end
      end
      fresh.reject { |_key, (activity, credit)| activity.zero? && credit.zero? }
    end

    # The same figures after the stored balances and activity are replaced by
    # the fresh sums, inside a transaction that is rolled back.
    def rebuilt_figures
      result = nil
      ActiveRecord::Base.transaction do
        @plan.accounts.each do |account|
          live = Transaction.where(account_id: account.id, deleted: false)
          account.update_columns(balance: live.sum(:amount), cleared_balance: live.where.not(cleared: "uncleared").sum(:amount), uncleared_balance: live.where(cleared: "uncleared").sum(:amount))
        end
        MonthCategory.where(category_id: @plan.categories.select(:id)).update_all(activity: 0, credit_activity: 0)
        fresh_activity.each do |(category_id, month), (activity, credit)|
          MonthCategory.find_or_initialize_by(category_id: category_id, month: month).update!(activity: activity, credit_activity: credit)
        end
        result = figures
        raise ActiveRecord::Rollback
      end
      result
    end
end
