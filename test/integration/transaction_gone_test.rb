require "test_helper"

# #472 A request whose row another request deleted after the controller looked
# it up: the writer refuses, nothing is written, the page stays usable. The
# race itself, on two connections, is TransactionDoubleWriteConcurrencyTest;
# here the deletion is made between the lookup and the writer's check.
# Synthetic data.
class TransactionGoneTest < ActionDispatch::IntegrationTest
  # Deletes the rows named in Thread.current[:vanish] just before the writer
  # looks again, as a request that committed in between would have.
  module Vanish
    private
      def ensure_live!(transaction)
        Transaction.where(id: transaction.id).update_all(deleted: true) if Thread.current[:vanish]&.include?(transaction.id)
        super unless Thread.current[:skip_guard] # the query count's baseline runs without the check
      end
  end
  TransactionWriter.prepend(Vanish)

  GONE = "This transaction was already deleted.".freeze

  setup do
    @user = User.create!(email_address: "gone@example.com", password: "password123")
    @token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Gone plan")
    @checking = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    group = @plan.category_groups.create!(name: "Needs")
    @groceries = group.categories.create!(budget: @plan, name: "Groceries")
    @writer = TransactionWriter.new(@plan)
    @row = add_row(-10_000, "a")
    @other = add_row(-4_000, "b")
  end

  teardown { Thread.current[:vanish] = Thread.current[:skip_guard] = nil }

  def add_row(amount, memo)
    @writer.persist_new!(@writer.build("account_id" => @checking.public_id, "date" => Date.current.iso8601, "amount" => amount, "category_id" => @groceries.public_id, "memo" => memo))
  end

  def vanish(*rows) = Thread.current[:vanish] = rows.map(&:id)

  def v1(id = nil) = "/v1/plans/#{@plan.public_id}/transactions#{"/#{id}" if id}"
  def headers = { "Authorization" => "Bearer #{@token}" }
  def register = users_budget_account_transactions_path(@plan.public_id, @checking.public_id)
  def row_path(row) = users_budget_account_transaction_path(@plan.public_id, @checking.public_id, row.public_id)

  test "v1 DELETE of a row deleted since the lookup answers 404.2 and reverses nothing" do
    vanish(@row)
    delete v1(@row.public_id), headers: headers

    assert_response :not_found
    assert_equal [ "404.2", "resource_not_found" ], response.parsed_body.fetch("error").values_at("id", "name")
    # The vanish stub only marks the row; nobody reversed it, so its amount is still counted.
    assert_equal 100_000 - 10_000 - 4_000, @checking.reload.balance
  end

  test "v1 PUT against a row deleted since the lookup answers 404.2 and writes nothing" do
    vanish(@row)
    self.put v1(@row.public_id), params: { transaction: { amount: -20_000 } }, headers: headers, as: :json

    assert_response :not_found
    assert_equal "404.2", response.parsed_body.fetch("error").fetch("id")
    assert_equal(-10_000, @row.reload.amount)
    assert_equal 100_000 - 10_000 - 4_000, @checking.reload.balance
  end

  test "v1 bulk PATCH with one such row is refused as an unknown id and changes none" do
    vanish(@row)
    patch v1, params: { transactions: [ { id: @other.public_id, memo: "changed" }, { id: @row.public_id, memo: "changed" } ] }, headers: headers, as: :json

    assert_response :bad_request
    assert_match "was not found for the given id", response.parsed_body.fetch("error").fetch("detail")
    assert_equal "b", @other.reload.memo
    assert_equal 100_000 - 10_000 - 4_000, @checking.reload.balance
  end

  test "the register's delete form shows the message and writes nothing" do
    vanish(@row)
    delete row_path(@row)

    assert_redirected_to register
    follow_redirect!
    assert_select "[role=alert]", text: /#{GONE}/
    assert_equal 100_000 - 10_000 - 4_000, @checking.reload.balance
    assert_select "td", text: /b/
  end

  test "the register's edit form shows the message with the typed values and writes nothing" do
    vanish(@row)
    patch row_path(@row), params: { transaction: { date: Date.current.iso8601, payee: "Corner Shop", category_id: @groceries.public_id, memo: "typed memo", outflow: "20.00", inflow: "" } }

    assert_response :unprocessable_entity
    assert_select "[role=alert]", text: /#{GONE}/
    assert_select "input[value='typed memo']"
    assert_equal(-10_000, @row.reload.amount)
    assert_equal 100_000 - 10_000 - 4_000, @checking.reload.balance
  end

  test "the bulk bar refuses the whole action when one row is gone" do
    vanish(@row)
    post bulk_users_budget_account_transactions_path(@plan.public_id, @checking.public_id), params: { operation: "delete", transaction_ids: [ @other.public_id, @row.public_id ] }

    assert_redirected_to register
    follow_redirect!
    assert_select "[role=alert]", text: /#{GONE} Nothing was changed\./
    assert_not @other.reload.deleted
    assert_equal 100_000 - 10_000 - 4_000, @checking.reload.balance
  end

  test "a loan payment deleted since the lookup shows the message on its delete form" do
    loan = Account.open!(budget: @plan, attributes: { "name" => "Car loan", "type" => "autoLoan", "balance" => -500_000, "interest_rate" => 6, "minimum_payment" => 20_000 })
    payment = loan.record_loan_payment!(from_account: @checking, amount: 20_000, date: Date.current)
    vanish(payment)
    delete users_budget_account_loan_payment_path(@plan.public_id, loan.public_id, payment.transfer_transaction.public_id)

    assert_redirected_to users_budget_account_transactions_path(@plan.public_id, loan.public_id)
    assert_equal GONE, flash[:alert]
  end

  test "an edit and a delete cost at most one more query than before the check" do
    measure = lambda do
      edited = add_row(-1_000, "m")
      removed = add_row(-2_000, "n")
      [ queries { Transaction.transaction { @writer.update!(edited, { "memo" => "x" }, rebuild_subs: false) } },
        queries { Transaction.transaction { @writer.destroy!(removed) } } ]
    end
    measure.call # warms schema and statement caches so the first run is not dearer
    guarded = measure.call
    baseline = without_guard { measure.call }

    guarded.zip(baseline).each { |with, without| assert_operator with - without, :<=, 1 }
  end

  private
    def queries
      count = 0
      counter = ->(*, payload) { count += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:cached] }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
      count
    end

    def without_guard
      Thread.current[:skip_guard] = true
      yield
    ensure
      Thread.current[:skip_guard] = nil
    end
end
