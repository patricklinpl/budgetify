require "test_helper"

# Two connections writing one category's month row at once (#462), on the file
# test database. [engineering] Not transactional: each thread needs its own
# connection and must see the other's commits. Synthetic data.
#
# Every run makes the race happen: a thread pauses right after its first
# lookup of the month's row until the other thread has also looked, so on the
# old code both see the same (missing or outdated) row. With the write
# transaction the second thread cannot even start while the first holds the
# write lock, so the pause ends by its time limit instead.
class MonthAssignmentConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  PAUSE = 1.5 # seconds

  setup do
    @user = User.create!(email_address: "assign-race@example.com", password: "password123")
    @budget = PlanLifecycle.create_plan(@user, name: "Race plan")
    @month = Date.current.beginning_of_month
    @account = @budget.accounts.create!(name: "Checking", type: "checking", balance: 0)
    @category = @budget.category_groups.create!(name: "Bills").categories.create!(budget: @budget, name: "Rent")
  end

  teardown do
    # The movements point at the categories, so they go first.
    MoneyMovement.where(budget_id: @budget.id).delete_all
    MoneyMovementGroup.where(budget_id: @budget.id).delete_all
    User.find_by(id: @user&.id)&.destroy!
  end

  test "two first assignments both succeed, one row, the last one wins and the movements add up" do
    results = race(
      -> { MonthAssignment.set!(budget: @budget, category: @category, month: @month, amount: 10_000, user: @user) },
      -> { MonthAssignment.set!(budget: @budget, category: @category, month: @month, amount: 25_000, user: @user) }
    )

    assert_equal [ [], [] ], results.map { |r| r[:value].errors.full_messages }
    assert_equal 1, rows.count
    # Either request may run first; the second moves the difference from what
    # the first stored.
    assert_includes [ [ 10_000, 15_000 ], [ 25_000, -15_000 ] ], signed_movements
    assert_equal rows.first.budgeted, moved_into_category
  end

  test "two assignments to an existing row move the difference from what the first stored" do
    MonthAssignment.set!(budget: @budget, category: @category, month: @month, amount: 5_000, user: @user)

    results = race(
      -> { MonthAssignment.set!(budget: @budget, category: @category, month: @month, amount: 10_000, user: @user) },
      -> { MonthAssignment.set!(budget: @budget, category: @category, month: @month, amount: 25_000, user: @user) }
    )

    assert_equal [ [], [] ], results.map { |r| r[:value].errors.full_messages }
    assert_equal 1, rows.count
    # Either request may run first; the second moves the difference from what
    # the first stored.
    assert_includes [ [ 5_000, 5_000, 15_000 ], [ 5_000, 20_000, -15_000 ] ], signed_movements
    assert_equal rows.first.budgeted, moved_into_category
  end

  test "an assignment and a new transaction in the same category keep both activity and assigned" do
    results = race(
      -> { MonthAssignment.set!(budget: @budget, category: @category, month: @month, amount: 10_000, user: @user) },
      lambda {
        Transaction.transaction do
          spend = @budget.transactions.create!(account: @account, date: @month, amount: -4_000, category: @category)
          spend.apply_amounts!(1)
        end
      }
    )

    assert_equal [], results.find { |r| r[:index] == 0 }[:value].errors.full_messages
    assert_equal 1, rows.count
    assert_equal 10_000, rows.first.budgeted
    assert_equal(-4_000, rows.first.activity)
    assert_equal 10_000, moved_into_category
  end

  test "a snooze and an assignment of the same category both stay" do
    MonthlyTarget.set!(@category, 50_000, month: @month)

    results = race(
      -> { MonthlyTarget.snooze!(@category, month: @month, snoozed: true) },
      -> { MonthAssignment.set!(budget: @budget, category: @category, month: @month, amount: 10_000, user: @user) }
    )

    assert_equal [], results.find { |r| r[:index] == 1 }[:value].errors.full_messages
    assert_equal 1, rows.count
    assert rows.first.snoozed?
    assert_equal 10_000, rows.first.budgeted
    assert_equal 10_000, moved_into_category
  end

  test "an invalid assignment returns its errors and writes nothing, also inside a caller's transaction" do
    saved = MonthCategory.transaction do
      @category.update!(name: "Rent and utilities")
      MonthAssignment.set!(budget: @budget, category: @category, month: nil, amount: 10_000, user: @user)
    end

    assert_predicate saved.errors, :any?
    assert_equal "Rent and utilities", @category.reload.name
    assert_equal 0, rows.count
    assert_equal 0, MoneyMovement.where(budget_id: @budget.id).count
  end

  private
    def rows = MonthCategory.uncached { MonthCategory.where(category_id: @category.id, month: @month).order(:id) }

    # What each movement did to the category, in the order they were written.
    def signed_movements
      MoneyMovement.uncached { MoneyMovement.where(budget_id: @budget.id).order(:id).map { |m| m.to_category_id == @category.id ? m.amount : -m.amount } }
    end

    def moved_into_category
      MoneyMovement.uncached do
        scope = MoneyMovement.where(budget_id: @budget.id)
        scope.where(to_category_id: @category.id).sum(:amount) - scope.where(from_category_id: @category.id).sum(:amount)
      end
    end

    # Runs the two actions on their own connections and returns
    # [{ value:, index: }, ...] in the order they finished, which is not
    # certain to be the order they wrote in. `index` says which action it was.
    def race(first, second)
      state = { mutex: Mutex.new, cv: ConditionVariable.new, looked: 0, finished: [] }
      subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |*, payload|
        next unless Thread.current[:race_pending] && payload[:sql].match?(/\ASELECT .* FROM "month_categories"/m)

        Thread.current[:race_pending] = false
        pause_until_both_looked(state)
      end

      threads = [ first, second ].each_with_index.map do |action, index|
        Thread.new do
          Thread.current[:race_pending] = true
          ActiveRecord::Base.connection_pool.with_connection do
            value = action.call
            state[:mutex].synchronize { state[:finished] << { value: value, index: index } }
          end
        end
      end
      threads.each(&:join)
      state[:finished]
    ensure
      ActiveSupport::Notifications.unsubscribe(subscriber) if subscriber
    end

    def pause_until_both_looked(state)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + PAUSE
      state[:mutex].synchronize do
        state[:looked] += 1
        state[:cv].broadcast
        while state[:looked] < 2
          left = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
          break if left <= 0

          state[:cv].wait(state[:mutex], left)
        end
      end
    end
end
