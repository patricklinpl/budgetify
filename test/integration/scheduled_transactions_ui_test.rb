require "test_helper"

# #61 UI slice 1: scheduled transactions on the account register - list,
# create, edit, delete and Undo of delete. Requirement vectors verified here:
# - SCHED-01 (T): saving a future twiceAMonth schedule changes no working
#   balance and posts no activity; the row lists on the register.
# - SCHED-02 (T): deleting removes the row, the working balance is unchanged,
#   and Undo restores the schedule exactly.
# The audit dates ran on 2026-11-23; these tests use dates relative to
# Date.current so the same checks hold on any day. Enter Now, create/edit
# Undo, transfers and splits are later slices and not asserted here.
class ScheduledTransactionsUiTest < ActionDispatch::IntegrationTest
  TURBO = { "X-Turbo-Request-Id" => "t1" }.freeze

  setup do
    @user = User.create!(email_address: "scheduled-ui@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Scheduled plan")
    @account = @budget.accounts.create!(name: "Checking", type: "checking")
    group = @budget.category_groups.create!(name: "Everyday")
    @groceries = group.categories.create!(budget: @budget, name: "Groceries")
    @date = Date.current.advance(days: 12)
  end

  def register_path = users_budget_account_transactions_path(@budget.public_id, @account.public_id)
  def new_path = new_users_budget_account_scheduled_transaction_path(@budget.public_id, @account.public_id)
  def collection_path = users_budget_account_scheduled_transactions_path(@budget.public_id, @account.public_id)
  def sched_path(scheduled, action = nil)
    helper = action ? "#{action}_users_budget_account_scheduled_transaction_path" : "users_budget_account_scheduled_transaction_path"
    send(helper, @budget.public_id, @account.public_id, scheduled.public_id)
  end

  def valid_params(extra = {})
    { scheduled_transaction: { date: @date.iso8601, frequency: "twiceAMonth", payee: "Landlord", category_id: @groceries.public_id, memo: "rent", outflow: "10", inflow: "" }.merge(extra) }
  end

  def create_schedule!(attributes = {})
    @budget.scheduled_transactions.create!({ account: @account, date_first: @date, date_next: @date, frequency: "twiceAMonth", amount: -10_000, payee: @budget.payees.create!(name: "Landlord"), category: @groceries }.merge(attributes))
  end

  def activity
    @groceries.month_categories.find_by(month: Date.current.beginning_of_month)&.activity.to_i
  end

  test "SCHED-01: saving a future twiceAMonth schedule lists it and changes no balance or activity" do
    get new_path
    assert_response :success
    assert_select "input[type=date][name='scheduled_transaction[date]']"
    assert_select "select[name='scheduled_transaction[frequency]'] option[value=twiceAMonth]", text: "Twice a month"

    assert_no_difference -> { Transaction.count } do
      assert_difference -> { ScheduledTransaction.count }, 1 do
        post collection_path, params: valid_params, headers: TURBO
      end
    end
    assert_redirected_to register_path
    scheduled = @budget.scheduled_transactions.last
    assert_equal [ @date, @date, "twiceAMonth", -10_000, "rent" ], [ scheduled.date_first, scheduled.date_next, scheduled.frequency, scheduled.amount, scheduled.memo ]
    assert_equal [ "Landlord", @groceries.id ], [ scheduled.payee.name, scheduled.category_id ]
    assert_equal 0, @account.reload.balance
    assert_equal 0, activity

    get register_path, headers: TURBO
    assert_select "tr.data-table__row--scheduled" do
      assert_select "td[data-label=Date]", text: /#{@date.iso8601} \(scheduled, Twice a month\)/
      assert_select "td[data-label=Status]", text: /Scheduled/
      assert_select "td[data-label=Payee]", text: "Landlord"
      assert_select "td[data-label=Category]", text: "Groceries"
      assert_select "td[data-label=Outflow]", text: "$10.00"
    end
  end

  test "SCHED-02: delete removes the row with no balance change and Undo restores it; Redo deletes again" do
    get register_path
    scheduled = create_schedule!
    before = scheduled.attributes.slice(*UndoSnapshot::SCHED_FIELDS)

    assert_no_difference -> { Transaction.count } do
      delete sched_path(scheduled), headers: TURBO
    end
    assert_redirected_to register_path
    assert scheduled.reload.deleted
    assert_equal 0, @account.reload.balance
    assert_equal 0, activity
    get register_path, headers: TURBO
    assert_select "tr.data-table__row--scheduled", count: 0

    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_equal before, scheduled.reload.attributes.slice(*UndoSnapshot::SCHED_FIELDS)
    get register_path, headers: TURBO
    assert_select "tr.data-table__row--scheduled", count: 1
    assert_select "p.shell-undo-status", text: /Undid deleting the scheduled transaction/

    post users_budget_redo_path(@budget.public_id), headers: TURBO
    assert scheduled.reload.deleted
    get register_path, headers: TURBO
    assert_select "tr.data-table__row--scheduled", count: 0
  end

  test "editing a schedule saves new values with no balance or activity effect" do
    scheduled = create_schedule!
    get sched_path(scheduled, :edit)
    assert_response :success
    assert_select "input[name='scheduled_transaction[date]'][value=?]", @date.iso8601
    assert_select "option[value=twiceAMonth][selected]"

    new_date = Date.current.advance(months: 2, days: 3)
    patch sched_path(scheduled), params: valid_params(date: new_date.iso8601, frequency: "monthly", memo: "updated", outflow: "25"), headers: TURBO
    assert_redirected_to register_path
    scheduled.reload
    assert_equal [ new_date, new_date, "monthly", -25_000, "updated" ], [ scheduled.date_first, scheduled.date_next, scheduled.frequency, scheduled.amount, scheduled.memo ]
    assert_equal 0, @account.reload.balance
    assert_equal 0, activity
  end

  test "an inflow saves as a positive amount" do
    post collection_path, params: valid_params(outflow: "", inflow: "100+20"), headers: TURBO
    assert_equal 120_000, @budget.scheduled_transactions.last.amount
    assert_equal 0, @account.reload.balance
  end

  test "a past or today date is refused and nothing is saved" do
    [ Date.current, Date.current - 1 ].each do |date|
      assert_no_difference -> { ScheduledTransaction.count } do
        post collection_path, params: valid_params(date: date.iso8601), headers: TURBO
      end
      assert_response :unprocessable_entity
      assert_select "[role=alert]", text: /must be in the future/
      assert_select "[role=alert]", text: /Nothing was changed/
    end
  end

  test "a date more than five years ahead is refused" do
    assert_no_difference -> { ScheduledTransaction.count } do
      post collection_path, params: valid_params(date: Date.current.advance(years: 5, days: 1).iso8601), headers: TURBO
    end
    assert_response :unprocessable_entity
    assert_select "[role=alert]", text: /five years/
  end

  test "invalid money text, both amounts, a bad frequency and a bad category are refused" do
    assert_no_difference -> { ScheduledTransaction.count } do
      post collection_path, params: valid_params(outflow: "abc"), headers: TURBO
      assert_response :unprocessable_entity
      assert_select "#scheduled_transaction_outflow-err[role=alert]", text: /\S/

      post collection_path, params: valid_params(inflow: "5"), headers: TURBO
      assert_response :unprocessable_entity
      assert_select "[role=alert]", text: /not both/

      post collection_path, params: valid_params(frequency: "hourly"), headers: TURBO
      assert_response :unprocessable_entity
      assert_select "[role=alert]", text: /frequency from the list/

      post collection_path, params: valid_params(category_id: "nope"), headers: TURBO
      assert_response :unprocessable_entity
      assert_select "[role=alert]", text: /category from the list/
    end
    assert_equal 0, @budget.payees.where(name: "Landlord").count
  end

  test "a new payee name creates one payee, reused on the next save" do
    post collection_path, params: valid_params, headers: TURBO
    post collection_path, params: valid_params, headers: TURBO
    assert_equal 1, @budget.payees.where(name: "Landlord").count
    assert_equal 2, @budget.scheduled_transactions.count
  end

  test "a blank save stores a zero-amount unscheduled-payee row, matching the blank-transaction call" do
    post collection_path, params: valid_params(payee: "", category_id: "", memo: "", outflow: "", inflow: "", frequency: "never"), headers: TURBO
    assert_redirected_to register_path
    scheduled = @budget.scheduled_transactions.last
    assert_equal [ 0, nil, nil, "never" ], [ scheduled.amount, scheduled.payee_id, scheduled.category_id, scheduled.frequency ]
  end

  test "another plan's or another account's scheduled transaction is a 404" do
    scheduled = create_schedule!
    other_account = @budget.accounts.create!(name: "Savings", type: "savings")
    get edit_users_budget_account_scheduled_transaction_path(@budget.public_id, other_account.public_id, scheduled.public_id)
    assert_response :not_found

    other_user = User.create!(email_address: "other-scheduled-ui@example.com", password: "password123")
    other_budget = PlanLifecycle.create_plan(other_user, name: "Other plan")
    other_schedule = other_budget.scheduled_transactions.create!(account: other_budget.accounts.create!(name: "Other", type: "checking"), date_first: @date, date_next: @date, frequency: "monthly", amount: -1_000)
    get sched_path(other_schedule, :edit)
    assert_response :not_found
    patch sched_path(other_schedule), params: valid_params, headers: TURBO
    assert_response :not_found
    delete sched_path(other_schedule), headers: TURBO
    assert_response :not_found
    assert_not other_schedule.reload.deleted
  end

  test "scheduled rows do not change the register balance line and survive the payee search filter" do
    scheduled = create_schedule!
    post users_budget_account_transactions_path(@budget.public_id, @account.public_id),
      params: { transaction: { date: Date.current.iso8601, payee: "Shop", category_id: "", memo: "", outflow: "3", inflow: "" } }, headers: TURBO
    assert_equal(-3_000, @account.reload.balance)

    get register_path, headers: TURBO
    assert_select "tr.data-table__row--scheduled", count: 1
    get users_budget_account_transactions_path(@budget.public_id, @account.public_id, q: "no match"), headers: TURBO
    assert_select "tr.data-table__row--scheduled", count: 1
    assert_select "td[data-label=Payee]", text: "Shop", count: 0
    assert scheduled.reload.persisted?
  end
end
