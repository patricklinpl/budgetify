require "test_helper"

# Two moves from one category at once (#408), on the file test database,
# following MonthAssignmentConcurrencyTest. [engineering] Not transactional:
# each thread has its own connection. A thread pauses right after its first
# read of month rows until the other has also read, so on code without the
# write transaction both would see the same Available. Which thread finishes
# first is not asserted. Synthetic data.
class MoneyMoveConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  PAUSE = 1.5 # seconds

  setup do
    @user = User.create!(email_address: "move-race@example.com", password: "password123")
    @budget = PlanLifecycle.create_plan(@user, name: "Move race plan")
    @month = Date.current.beginning_of_month
    @source = @budget.categories.find_by!(name: "Groceries")
    @first = @budget.categories.find_by!(name: "Dining out")
    @second = @budget.categories.find_by!(name: "Utilities")
    MonthAssignment.set!(budget: @budget, category: @source, month: @month, amount: 100_000, user: @user)
  end

  teardown do
    MoneyMovement.where(budget_id: @budget.id).delete_all
    MoneyMovementGroup.where(budget_id: @budget.id).delete_all
    User.find_by(id: @user&.id)&.destroy!
  end

  test "two moves of 60.00 from a category with 100.00 take the money once" do
    results = race(
      -> { move(@first, 60_000) },
      -> { move(@second, 60_000) }
    )

    assert_equal 1, results.count { |r| r[:value] == :moved }
    refused = results.find { |r| r[:value] != :moved }[:value]
    assert_kind_of MoneyMove::Refused, refused
    assert_match(/has only \$40\.00 available/, refused.message)
    assert_equal 40_000, assigned(@source)
    assert_equal 60_000, assigned(@first) + assigned(@second)
    assert_equal 1, MoneyMovement.uncached { MoneyMovement.where(budget_id: @budget.id, from_category_id: @source.id).where.not(to_category_id: nil).count }
  end

  test "two moves of 40.00 both fit and the source ends at 20.00" do
    results = race(-> { move(@first, 40_000) }, -> { move(@second, 40_000) })

    assert_equal [ :moved, :moved ], results.map { |r| r[:value] }
    assert_equal 20_000, assigned(@source)
    assert_equal [ 40_000, 40_000 ], [ assigned(@first), assigned(@second) ]
  end

  private
    def move(destination, amount)
      MoneyMove.move!(budget: @budget, source: @source, destination: destination, month: @month, amount: amount, user: @user)
      :moved
    rescue MoneyMove::Refused => e
      e
    end

    def assigned(category) = MonthCategory.uncached { MonthCategory.find_by(category_id: category.id, month: @month)&.budgeted.to_i }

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
