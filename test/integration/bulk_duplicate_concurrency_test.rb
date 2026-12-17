require "test_helper"

# #478 [engineering]: a real register Duplicate request keeps its first
# lookup while a second connection commits a DELETE of one selected row.
class BulkDuplicateConcurrencyTest < ActionDispatch::IntegrationTest
  self.use_transactional_tests = false

  setup do
    @user = User.create!(email_address: "bulk-duplicate-#{SecureRandom.hex(5)}@example.com", password: "password123")
    @token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Bulk duplicate race")
    @account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    @category = @plan.category_groups.create!(name: "Needs").categories.create!(budget: @plan, name: "Groceries")
    @survivor = add_row(-4_000, "Keep me")
    @removed = add_row(-10_000, "Delete me")
  end

  teardown do
    if @plan
      UndoStep.where(budget: @plan).delete_all
      Transaction.where(budget: @plan).delete_all
    end
    User.find_by(id: @user&.id)&.destroy!
  end

  test "deleting one selected row after lookup refuses the whole Duplicate, leaving no clone or Undo step" do
    plan_id = @plan.public_id
    removed_id = @removed.public_id
    looked_up = nil
    winner = nil
    hook = Module.new do
      define_method(:bulk_problem) do |rows, operation|
        callback = Thread.current[:bulk_duplicate_after_lookup]
        if operation == "duplicate" && callback
          Thread.current[:bulk_duplicate_after_lookup] = nil
          callback.call(rows)
        end
        super(rows, operation)
      end
      private :bulk_problem
    end
    Users::TransactionsController.prepend(hook)

    Thread.current[:bulk_duplicate_after_lookup] = lambda do |rows|
      looked_up = rows.to_h { |row| [ row.public_id, row.deleted? ] }
      Transaction.with_connection do |duplicate_connection|
        winner = Thread.new do
          Transaction.with_connection do |delete_connection|
            request = ActionDispatch::Integration::Session.new(Rails.application)
            request.delete "/v1/plans/#{plan_id}/transactions/#{removed_id}", headers: { "Authorization" => "Bearer #{@token}" }
            [ !duplicate_connection.equal?(delete_connection), request.response.status, snapshot ]
          end
        end.value
      end
    end
    post bulk_users_budget_account_transactions_path(plan_id, @account.public_id),
      params: { operation: "duplicate", transaction_ids: [ @survivor.public_id, removed_id ] }
    assert_redirected_to users_budget_account_transactions_path(plan_id, @account.public_id)
    assert_equal({ @survivor.public_id => false, removed_id => false }, looked_up)
    assert winner.first, "the competing DELETE must use another database connection"
    assert_equal 200, winner[1]
    assert @removed.reload.deleted?
    assert_not @survivor.reload.deleted?
    assert_equal 96_000, @account.reload.balance
    assert_equal winner.last, snapshot, "Duplicate must not write any rows, balance/activity, or Undo history"
    assert_equal "This transaction was already deleted. Nothing was changed.", flash[:alert]
    follow_redirect!
    assert_select "[role=alert]", text: "This transaction was already deleted. Nothing was changed."
  ensure
    Thread.current[:bulk_duplicate_after_lookup] = nil
    hook&.send(:remove_method, :bulk_problem)
  end

  private
    def add_row(amount, memo)
      writer = TransactionWriter.new(@plan)
      writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601,
        "amount" => amount, "category_id" => @category.public_id, "memo" => memo))
    end

    def snapshot
      Transaction.uncached do
        [ Transaction.where(budget: @plan).order(:id).map(&:attributes),
          Account.find(@account.id).attributes,
          MonthCategory.where(category_id: @category.id).order(:id).map(&:attributes),
          UndoStep.where(budget: @plan).order(:id).map(&:attributes) ]
      end
    end
end
