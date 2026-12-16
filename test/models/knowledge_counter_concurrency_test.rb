require "test_helper"

# Two connections stamping one plan at once, on the file test database (#451).
# [engineering] Not transactional: each thread needs its own connection and
# must see the other's commits. On the old code each thread counts up from the
# value it loaded, so the assertion does not depend on how they interleave.
class KnowledgeCounterConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  WRITES = 25

  setup do
    @user = User.create!(email_address: "sync-threads@example.com", password: "password123")
    @plan = @user.budgets.create!(name: "Threads")
  end

  teardown do
    User.find_by(id: @user&.id)&.destroy!
  end

  test "two threads writing at once never get the same stamp" do
    before = Budget.find(@plan.id).server_knowledge
    user_before = User.find(@user.id).server_knowledge
    loaded = Queue.new
    start = Queue.new

    threads = Array.new(2) do
      Thread.new do
        Budget.connection_pool.with_connection do
          plan = Budget.includes(:user).find(@plan.id)
          loaded << true
          start.pop
          Array.new(WRITES) do
            stamp = plan.next_knowledge!
            Thread.pass
            stamp
          end
        end
      end
    end
    2.times { loaded.pop }
    2.times { start << true }
    stamps = threads.flat_map(&:value)

    assert_equal ((before + 1)..(before + 2 * WRITES)).to_a, stamps.sort
    assert_equal user_before + 2 * WRITES, User.uncached { User.find(@user.id).server_knowledge }
  end
end
