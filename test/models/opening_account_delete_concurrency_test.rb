require "test_helper"

# #478: keep both request lookups on separate, real database connections.
class OpeningAccountDeleteConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  setup do
    @user = User.create!(email_address: "opening-delete-#{SecureRandom.hex(5)}@example.com", password: "password123")
    @plan = PlanLifecycle.create_plan(@user, name: "Opening-only account")
    @account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    @opening = @account.transactions.not_deleted.sole
  end

  teardown do
    Transaction.where(budget_id: @plan.id).delete_all if @plan
    Payee.where(transfer_account_id: @account.id).delete_all if @account
    User.find_by(id: @user&.id)&.destroy!
  end

  test "the second opening-only delete returns not found without changing any balances or records" do
    after_winner = nil
    assert_raises(ActiveRecord::RecordNotFound) do
      with_stale_delete do
        Account.find(@account.id).delete_opening_only!
        after_winner = snapshot
      end
    end
    assert_equal after_winner, snapshot
    assert_deleted_and_zeroed
  end

  test "deleting after the opening amount changed reverses the latest account balance" do
    with_stale_delete do
      row = Transaction.find(@opening.id)
      Transaction.transaction { TransactionWriter.new(@plan).update!(row, { "amount" => 125_000 }, rebuild_subs: false) }
      assert_equal [ 125_000, 125_000 ], [ @account.reload.balance, @opening.reload.amount ]
    end

    assert_deleted_and_zeroed
    assert_equal 125_000, @opening.reload.amount
  end

  private
    def with_stale_delete
      loaded = Queue.new
      proceed = Queue.new
      worker = Thread.new do
        Thread.current.report_on_exception = false
        ActiveRecord::Base.connection_pool.with_connection do
          ActiveRecord::Base.cache do
            account = @plan.accounts.not_deleted.find(@account.id)
            loaded << true
            raise "timed out waiting for the other write" unless proceed.pop(timeout: 5)
            account.delete_opening_only!
          end
        end
      end
      raise "timed out waiting for the first account lookup" unless loaded.pop(timeout: 5)
      begin
        yield
      ensure
        proceed << true
      end
      worker.value
    end

    def snapshot
      [ @account.reload.attributes, @opening.reload.attributes, @plan.reload.attributes,
        MonthSerializer.new(@plan, Date.current.beginning_of_month).as_json.fetch(:to_be_budgeted) ]
    end

    def assert_deleted_and_zeroed
      assert @account.reload.deleted?
      assert @opening.reload.deleted?
      assert_equal [ 0, 0, 0 ], [ @account.balance, @account.cleared_balance, @account.uncleared_balance ]
      assert_equal 0, MonthSerializer.new(@plan.reload, Date.current.beginning_of_month).as_json.fetch(:to_be_budgeted)
    end
end
