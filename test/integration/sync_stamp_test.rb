require "test_helper"

# A sync stamp is the value its own increment wrote (#451). Each test holds a
# copy of the plan (or user) loaded before another request wrote three rows,
# lets a client read the counter, and then writes through the stale copy.
# [engineering] How the counter is incremented and read is our choice; that a
# delta returns what changed after last_knowledge_of_server is the v1 contract.
class SyncStampTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @user = User.create!(email_address: "sync-stamp@example.com", password: "password123")
    @token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    @plan = @user.budgets.create!(name: "Everyday")
    group = @plan.category_groups.create!(name: "Everyday Expenses")
    @category = group.categories.create!(budget: @plan, name: "Groceries")
    @account = @plan.accounts.create!(name: "Checking", type: "checking", on_budget: true)

    # The first copy is loaded now; the second copy then writes three rows.
    @stale = Budget.find(@plan.id)
    @stale.user
    other = Budget.find(@plan.id)
    3.times { |i| other.payees.create!(name: "Concurrent #{i}") }
    @client = get_data("/v1/plans/#{@plan.public_id}/payees").fetch("server_knowledge")
    @earlier = Budget.find(@plan.id).server_knowledge
    assert_operator @stale.server_knowledge, :<, @earlier
  end

  teardown do
    Rails.cache.clear
  end

  test "a transaction written through a stale plan is in the delta" do
    row = Transaction.create!(budget: @stale, account: @account, date: Date.current, amount: -7000)

    assert_stamp row.knowledge
    assert_includes delta("transactions").fetch("transactions").map { |t| t["id"] }, row.public_id
  end

  test "a category written through a stale plan is in the delta" do
    category = Category.find(@category.id)
    category.budget = @stale
    category.update!(name: "Food")

    assert_stamp category.knowledge
    ids = delta("categories").fetch("category_groups").flat_map { |g| g["categories"].map { |c| c["id"] } }
    assert_includes ids, category.public_id
  end

  test "an account written through a stale plan is in the delta" do
    account = Account.find(@account.id)
    account.budget = @stale
    account.update!(name: "Current account")

    assert_stamp account.knowledge
    assert_includes delta("accounts").fetch("accounts").map { |a| a["id"] }, account.public_id
  end

  test "a payee written through a stale plan is in the delta" do
    payee = Payee.create!(budget: @stale, name: "Corner shop")

    assert_stamp payee.knowledge
    assert_includes delta("payees").fetch("payees").map { |p| p["id"] }, payee.public_id
  end

  test "a scheduled transaction written through a stale plan is in the delta" do
    scheduled = ScheduledTransaction.create!(budget: @stale, account: @account, amount: -5000,
      date_first: Date.current + 7, date_next: Date.current + 7, frequency: "monthly")

    assert_stamp scheduled.knowledge
    assert_includes delta("scheduled_transactions").fetch("scheduled_transactions").map { |s| s["id"] }, scheduled.public_id
  end

  test "an assignment written through a stale plan puts its month and category in the delta" do
    category = Category.find(@category.id)
    category.budget = @stale
    MonthCategory.create!(category: category, month: Date.current.beginning_of_month, budgeted: 7000)

    assert_stamp Category.find(category.id).knowledge
    months = delta("months").fetch("months").map { |m| m["month"] }
    assert_includes months, Date.current.beginning_of_month.iso8601
  end

  test "a month summary stamp through a stale plan puts the months in the delta" do
    @stale.stamp_month_summaries!

    internal = @plan.categories.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
    assert_stamp internal.knowledge
    assert_not_empty delta("months").fetch("months")
  end

  test "several stamps through one stale plan keep rising" do
    stamps = Array.new(3) do |i|
      payee = Payee.create!(budget: @stale, name: "Own #{i}")
      Payee.create!(budget: Budget.find(@plan.id), name: "Theirs #{i}")
      payee.knowledge
    end

    assert_equal [ @earlier + 1, @earlier + 3, @earlier + 5 ], stamps
  end

  test "the stamp is set on the object without marking it as changed" do
    value = @stale.next_knowledge!

    assert_equal @earlier + 1, value
    assert_equal value, @stale.server_knowledge
    assert_equal Budget.find(@plan.id).knowledge, @stale.knowledge
    assert_not_predicate @stale, :changed?
    assert_not_predicate @stale.user, :changed?
  end

  test "a plan renamed through a stale user is in the plans delta" do
    stale_user = User.find(@user.id)
    other = User.find(@user.id)
    3.times { other.next_server_knowledge! }
    client = get_data("/v1/plans").fetch("server_knowledge")

    plan = Budget.find(@plan.id)
    plan.user = stale_user
    plan.update!(name: "Household")

    assert_operator plan.knowledge, :>, client
    assert_equal client + 1, stale_user.server_knowledge
    assert_not_predicate stale_user, :changed?
    assert_includes delta_plans(client), plan.public_id
  end

  test "a child write through a stale user puts the plan in the plans delta" do
    other = User.find(@user.id)
    3.times { other.next_server_knowledge! }
    client = get_data("/v1/plans").fetch("server_knowledge")

    Payee.create!(budget: @stale, name: "Corner shop")

    assert_equal client + 1, Budget.find(@plan.id).knowledge
    assert_includes delta_plans(client), @plan.public_id
  end

  # After a rollback the object still holds the rolled-back stamp, and the next
  # increment returns that same number. The save must write it all the same.
  {
    "a plan" => [ -> { Budget.find(@plan.id) }, :name ],
    "an account" => [ -> { Account.find(@account.id) }, :note ],
    "a category" => [ -> { Category.find(@category.id) }, :name ],
    "a category group" => [ -> { CategoryGroup.find(@category.category_group_id) }, :name ],
    "a payee" => [ -> { @plan.payees.create!(name: "Corner shop") }, :name ],
    "a payee location" => [ -> { PayeeLocation.create!(payee: @plan.payees.create!(name: "Corner shop"), latitude: "1", longitude: "2") }, :latitude ],
    "a transaction" => [ -> { new_transaction }, :memo ],
    "a subtransaction" => [ -> { SubTransaction.create!(parent_transaction: new_transaction, amount: -7000) }, :memo ],
    "a scheduled transaction" => [ -> { ScheduledTransaction.create!(budget: @plan, account: @account, amount: -5000, date_first: Date.current + 7, date_next: Date.current + 7, frequency: "monthly") }, :memo ],
    "a money movement" => [ -> { MoneyMovement.create!(budget: @plan, month: Date.current.beginning_of_month, amount: 7000) }, :note ],
    "a money movement group" => [ -> { MoneyMovementGroup.create!(budget: @plan, month: Date.current.beginning_of_month, group_created_at: Time.current) }, :note ]
  }.each do |label, (build, attribute)|
    test "#{label} saved again after a rolled-back save stores its stamp" do
      record = instance_exec(&build)
      ApplicationRecord.transaction(requires_new: true) do
        record.update!(attribute => "1.5")
        raise ActiveRecord::Rollback
      end
      rolled_back = record.knowledge

      record.update!(attribute => "2.5")

      counter = record.is_a?(Budget) ? User.find(@user.id).server_knowledge : Budget.find(@plan.id).server_knowledge
      assert_equal rolled_back, record.knowledge, "the increment did not repeat the rolled-back number"
      assert_equal record.knowledge, record.class.find(record.id).knowledge
      assert_equal counter, record.class.find(record.id).knowledge
    end
  end

  private
    def new_transaction
      Transaction.create!(budget: @plan, account: @account, date: Date.current, amount: -7000)
    end

    def assert_stamp(stamp)
      assert_operator stamp, :>, @earlier, "stamp is not higher than every earlier one"
      assert_operator stamp, :>, @client, "stamp is not higher than what the client holds"
    end

    def delta(resource)
      get_data("/v1/plans/#{@plan.public_id}/#{resource}", last_knowledge_of_server: @client)
    end

    def delta_plans(knowledge)
      get_data("/v1/plans", last_knowledge_of_server: knowledge).fetch("plans").map { |p| p["id"] }
    end

    def get_data(path, **query)
      get path, params: query, headers: { "Authorization" => "Bearer #{@token}" }
      assert_response :ok
      response.parsed_body.fetch("data")
    end
end
