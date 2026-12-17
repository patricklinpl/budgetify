require "test_helper"

# #413 [engineering]: two requests saving the same value at once. The value is
# read again inside the write transaction, so exactly one of them writes and
# records an Undo step.
class ExpectedIncomeConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @user = User.create!(email_address: "income-race-#{SecureRandom.hex(5)}@example.com", password: "password123")
    @plan = PlanLifecycle.create_plan(@user, name: "Income race")
    @session = @user.sessions.create!
  end

  teardown do
    UndoStep.where(budget_id: @plan.id).delete_all
    User.find_by(id: @user.id)&.destroy!
  end

  test "two saves of the same value write once and record one step" do
    ready = Queue.new
    go = Queue.new
    threads = Array.new(2) do
      Thread.new do
        Budget.with_connection do
          plan = Budget.find(@plan.id)
          history = UndoHistory.new(user: @user, budget: plan, session_key: @session.id, token: "race")
          ready << true
          go.pop
          plan.save_expected_income!(2_500_000, history: history)
        end
      end
    end
    2.times { ready.pop }
    2.times { go << true }
    results = threads.map(&:value)
    assert_equal [ false, true ], results.sort_by { |r| r ? 1 : 0 }
    assert_equal 2_500_000, Budget.find(@plan.id).expected_income
    assert_equal 1, UndoStep.where(budget_id: @plan.id).count
  end
end
