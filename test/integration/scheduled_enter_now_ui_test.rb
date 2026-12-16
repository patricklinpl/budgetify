require "test_helper"
require_relative "../models/scheduled_transaction_next_date_test"

# #61 UI slice 2: Enter Now from the account register. Requirement vectors
# verified here (the audit ran on 2026-11-23; these tests use dates relative
# to Date.current so the same checks hold on any day):
# - SCHED-01 (T, enter half): Enter Now posts one uncleared outflow dated
#   today and advances the retained schedule to its next date.
# - SCHED-BOUNDARY-01 (T): with a duplicate schedule, Enter Now advances only
#   the entered one; the original keeps its date. Cleared is unchanged, the
#   outflow lands in uncleared. Undo of Enter Now restores both.
# - SCHED-BOUNDARY-02 (T): after a date edit (no balance effect), Enter Now
#   posts today and advances Feb 15 to Feb 28.
# Undo of the create/edit steps inside those vectors is the later
# create/edit-Undo slice and is not asserted here.
class ScheduledEnterNowUiTest < ActionDispatch::IntegrationTest
  TURBO = { "X-Turbo-Request-Id" => "t1" }.freeze

  setup do
    @user = User.create!(email_address: "scheduled-enter@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Scheduled plan")
    @account = @budget.accounts.create!(name: "Checking", type: "checking")
    group = @budget.category_groups.create!(name: "Everyday")
    @groceries = group.categories.create!(budget: @budget, name: "Groceries")
    @payee = @budget.payees.create!(name: "Landlord")
    @date = Date.current.advance(days: 12)
  end

  def register_path = users_budget_account_transactions_path(@budget.public_id, @account.public_id)

  def enter_path(scheduled)
    enter_now_users_budget_account_scheduled_transaction_path(@budget.public_id, @account.public_id, scheduled.public_id)
  end

  def create_schedule!(attributes = {})
    @budget.scheduled_transactions.create!({ account: @account, date_first: @date, date_next: @date, frequency: "twiceAMonth",
      amount: -10_000, payee: @payee, category: @groceries, memo: "rent" }.merge(attributes))
  end

  def balances
    @account.reload
    [ @account.cleared_balance, @account.uncleared_balance, @account.balance ]
  end

  def activity
    @groceries.month_categories.find_by(month: Date.current.beginning_of_month)&.activity.to_i
  end

  # SCHED-03: the audit's twiceAMonth table driven end to end through the
  # register's Enter Now endpoint: each input is a persisted schedule's
  # date_next, the post creates one transaction and advances the row to the
  # expected next date. 2026-12-20 and 2027-02-15 are [reference T]; the
  # other 12 are the audit's client-helper vectors [reference C]. Time
  # travels to the audit date (2026-11-23) so every input is future-dated.
  ScheduledTransactionNextDateTest::VECTORS.each do |from, to|
    test "SCHED-03 end to end: Enter Now advances #{from} to #{to}" do
      travel_to Date.new(2026, 11, 23) do
        scheduled = create_schedule!(date_first: Date.parse(from), date_next: Date.parse(from))
        assert_difference -> { Transaction.count }, 1 do
          post enter_path(scheduled), params: { expected_date: scheduled.date_next.iso8601 }, headers: TURBO
        end
        assert_redirected_to register_path
        assert_equal Date.parse(to), scheduled.reload.date_next
      end
    end
  end

  # Enter Now on an existing schedule is not "adding" and stays available after the
  # account is closed. [engineering]
  test "Enter Now still works for an existing schedule on a closed account" do
    scheduled = create_schedule!
    @account.update!(closed: true)

    assert_difference -> { Transaction.count }, 1 do
      post enter_path(scheduled), params: { expected_date: scheduled.date_next.iso8601 }, headers: TURBO
    end
    assert_redirected_to register_path

    # The posting lands on the closed account with the schedule's values, and the
    # schedule advances exactly as it does on an open account.
    transaction = @budget.transactions.not_deleted.last
    assert_equal [ Date.current, -10_000, "uncleared", @account.id, @payee.id, @groceries.id, "rent" ],
      [ transaction.date, transaction.amount, transaction.cleared, transaction.account_id, transaction.payee_id, transaction.category_id, transaction.memo ]
    assert_equal ScheduledTransaction.next_twice_a_month(@date), scheduled.reload.date_next
    assert_operator scheduled.date_next, :>, @date
    assert_equal [ 0, -10_000, -10_000 ], balances
    assert @account.reload.closed
  end

  test "SCHED-01 enter half: Enter Now posts one uncleared transaction dated today and advances the schedule" do
    scheduled = create_schedule!
    get register_path
    assert_select "form[action=?]", enter_path(scheduled)

    assert_difference -> { Transaction.count }, 1 do
      post enter_path(scheduled), params: { expected_date: scheduled.date_next.iso8601 }, headers: TURBO
    end
    assert_redirected_to register_path
    follow_redirect!
    assert_select "[role=status]", text: /Entered the scheduled transaction/

    transaction = @budget.transactions.not_deleted.last
    assert_equal [ Date.current, -10_000, "uncleared", @account.id, @payee.id, @groceries.id, "rent" ],
      [ transaction.date, transaction.amount, transaction.cleared, transaction.account_id, transaction.payee_id, transaction.category_id, transaction.memo ]
    assert_equal ScheduledTransaction.next_twice_a_month(@date), scheduled.reload.date_next
    assert_equal [ 0, -10_000, -10_000 ], balances
    assert_equal(-10_000, activity)

    get register_path
    assert_select "tr.data-table__row--scheduled" do
      assert_select "td[data-label=Date]", text: /#{scheduled.date_next.iso8601} \(scheduled, Twice a month\)/
    end
    assert_select "tr.data-table__row:not(.data-table__row--scheduled)" do
      assert_select "td[data-label=Date]", text: Date.current.iso8601
      assert_select "td[data-label=Payee]", text: "Landlord"
      assert_select "td[data-label=Outflow]", text: "$10.00"
    end
  end

  test "Undo of Enter Now removes the posting and restores the schedule; Redo enters again" do
    scheduled = create_schedule!
    post enter_path(scheduled), params: { expected_date: scheduled.date_next.iso8601 }, headers: TURBO
    transaction = @budget.transactions.not_deleted.last
    advanced = scheduled.reload.date_next

    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert transaction.reload.deleted
    assert_equal @date, scheduled.reload.date_next
    assert_equal [ 0, 0, 0 ], balances
    assert_equal 0, activity
    get register_path, headers: TURBO
    assert_select "p.shell-undo-status", text: /Undid entering the scheduled transaction/
    assert_select "tr.data-table__row--scheduled", count: 1

    post users_budget_redo_path(@budget.public_id), headers: TURBO
    assert_not transaction.reload.deleted
    assert_equal advanced, scheduled.reload.date_next
    assert_equal [ 0, -10_000, -10_000 ], balances
  end

  test "SCHED-BOUNDARY-01: a duplicate advances alone; cleared is unchanged and the outflow lands in uncleared" do
    dec20 = Date.current.advance(days: 21)
    original = create_schedule!(date_first: dec20, date_next: dec20)
    duplicate = create_schedule!(date_first: dec20, date_next: dec20)

    post enter_path(duplicate), params: { expected_date: duplicate.date_next.iso8601 }, headers: TURBO
    assert_redirected_to register_path
    assert_equal ScheduledTransaction.next_twice_a_month(dec20), duplicate.reload.date_next
    assert_equal dec20, original.reload.date_next
    assert_equal 1, @budget.transactions.not_deleted.count
    assert_equal [ 0, -10_000, -10_000 ], balances

    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_equal dec20, duplicate.reload.date_next
    assert_equal 0, @budget.transactions.not_deleted.count
    assert_equal [ 0, 0, 0 ], balances
  end

  test "SCHED-BOUNDARY-02: editing the date has no balance effect; Enter Now advances Feb 15 to Feb 28" do
    year = Date.current.year + 2
    year += 1 while Date.leap?(year)
    feb15 = Date.new(year, 2, 15)
    scheduled = create_schedule!

    patch users_budget_account_scheduled_transaction_path(@budget.public_id, @account.public_id, scheduled.public_id),
      params: { scheduled_transaction: { date: feb15.iso8601, frequency: "twiceAMonth", payee: "Landlord", category_id: @groceries.public_id, memo: "rent", outflow: "10", inflow: "" } },
      headers: TURBO
    assert_redirected_to register_path
    assert_equal feb15, scheduled.reload.date_next
    assert_equal [ 0, 0, 0 ], balances
    assert_equal 0, @budget.transactions.not_deleted.count

    post enter_path(scheduled), params: { expected_date: scheduled.date_next.iso8601 }, headers: TURBO
    assert_equal Date.new(year, 2, 28), scheduled.reload.date_next
    transaction = @budget.transactions.not_deleted.last
    assert_equal [ Date.current, -10_000 ], [ transaction.date, transaction.amount ]
    assert_equal [ 0, -10_000, -10_000 ], balances

    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_equal feb15, scheduled.reload.date_next
    assert_equal [ 0, 0, 0 ], balances
  end

  test "unsupported schedules are refused with an alert and nothing changes" do
    gone = @budget.accounts.create!(name: "Old savings", type: "savings")
    to_deleted_account = create_schedule!(transfer_account: gone, payee: gone.transfer_payee, category: nil)
    gone.update!(deleted: true)
    split = create_schedule!
    split.scheduled_sub_transactions.create!(amount: -10_000, category: @groceries)

    [ to_deleted_account, split ].each do |scheduled|
      date_next = scheduled.date_next
      assert_no_difference -> { Transaction.count } do
        post enter_path(scheduled), params: { expected_date: scheduled.date_next.iso8601 }, headers: TURBO
      end
      assert_redirected_to register_path
      follow_redirect!
      assert_select "[role=alert]"
      assert_equal date_next, scheduled.reload.date_next
    end
    assert_equal [ 0, 0, 0 ], balances
  end

  test "the Enter Now button shows only for rows the engine can enter" do
    enterable = create_schedule!
    never = create_schedule!(frequency: "never")
    past = create_schedule!(date_first: Date.current - 30, date_next: Date.current - 2)
    transfer_account = @budget.accounts.create!(name: "Savings", type: "savings")
    transfer = create_schedule!(transfer_account: transfer_account, payee: transfer_account.transfer_payee, category: nil)
    gone = @budget.accounts.create!(name: "Old savings", type: "savings")
    create_schedule!(transfer_account: gone, payee: gone.transfer_payee, category: nil)
    gone.update!(deleted: true)
    split = create_schedule!
    split.scheduled_sub_transactions.create!(amount: -10_000, category: @groceries)

    get register_path
    assert_select "tr.data-table__row--scheduled", count: 6
    [ enterable, never, past, transfer ].each { |scheduled| assert_select "form[action=?]", enter_path(scheduled), count: 1 }
    assert_select "tr.data-table__row--scheduled form", count: 4
  end

  [ 0, 2 ].each do |days|
    test "Enter Now on a schedule #{days.zero? ? "due today" : "overdue"} posts dated its date; Undo restores it" do
      due = Date.current - days
      scheduled = create_schedule!(date_first: due, date_next: due, frequency: "monthly")
      assert_difference -> { Transaction.count }, 1 do
        post enter_path(scheduled), params: { expected_date: due.iso8601 }, headers: TURBO
      end
      assert_redirected_to register_path
      assert_equal due, @budget.transactions.not_deleted.last.date
      assert_equal due.advance(months: 1), scheduled.reload.date_next

      post users_budget_undo_path(@budget.public_id), headers: TURBO
      assert_equal due, scheduled.reload.date_next
      assert_equal [ 0, 0, 0 ], balances
    end
  end

  # [engineering] posting belongs to PostDueSchedulesJob; GET is read-only.
  test "opening the register or the plan with a due schedule posts nothing" do
    scheduled = create_schedule!(date_first: Date.current - 2, date_next: Date.current - 2)
    assert_no_difference -> { Transaction.count } do
      get register_path
      assert_response :success
      get users_budget_path(@budget.public_id)
    end
    assert_equal Date.current - 2, scheduled.reload.date_next
  end

  test "Enter Now on another plan's or account's schedule is a 404" do
    scheduled = create_schedule!
    other_user = User.create!(email_address: "other-enter@example.com", password: "password123")
    other_plan = PlanLifecycle.create_plan(other_user, name: "Other plan")
    other_account = other_plan.accounts.create!(name: "Checking", type: "checking")
    other_scheduled = other_plan.scheduled_transactions.create!(account: other_account, date_first: @date, date_next: @date, frequency: "twiceAMonth", amount: -10_000)

    post enter_now_users_budget_account_scheduled_transaction_path(other_plan.public_id, other_account.public_id, other_scheduled.public_id), headers: TURBO
    assert_response :not_found
    post enter_now_users_budget_account_scheduled_transaction_path(@budget.public_id, @account.public_id, other_scheduled.public_id), headers: TURBO
    assert_response :not_found
    other_account_2 = @budget.accounts.create!(name: "Savings", type: "savings")
    post enter_now_users_budget_account_scheduled_transaction_path(@budget.public_id, other_account_2.public_id, scheduled.public_id), headers: TURBO
    assert_response :not_found
    assert_equal 0, @budget.transactions.count
    assert_equal @date, scheduled.reload.date_next
  end

  test "SCHED-04 [engineering]: a replayed Enter Now posts one transaction and advances once; the replay is refused with no change" do
    scheduled = create_schedule!
    shown = scheduled.date_next.iso8601
    get register_path
    assert_select "form[action=?] input[name=expected_date][value=?]", enter_path(scheduled), shown

    assert_difference -> { Transaction.count }, 1 do
      post enter_path(scheduled), params: { expected_date: shown }, headers: TURBO
    end
    after_first = [ scheduled.reload.date_next, balances ]
    assert_no_difference -> { Transaction.count } do
      post enter_path(scheduled), params: { expected_date: shown }, headers: TURBO
    end
    follow_redirect!
    assert_select "[role=alert]", text: /already entered or has changed/
    assert_equal after_first, [ scheduled.reload.date_next, balances ]
  end

  test "SCHED-04 [engineering]: a request with no expected date is refused and changes nothing" do
    scheduled = create_schedule!
    assert_no_difference -> { Transaction.count } do
      post enter_path(scheduled), headers: TURBO
    end
    assert_equal @date, scheduled.reload.date_next
    assert_equal [ 0, 0, 0 ], balances
  end

  test "SCHED-04 Enter Now button and POST work for a non-twiceAMonth frequency" do
    scheduled = create_schedule!(frequency: "monthly", date_first: @date, date_next: @date)
    get register_path
    assert_select "form[action=?]", enter_path(scheduled), count: 1

    assert_difference -> { Transaction.count }, 1 do
      post enter_path(scheduled), params: { expected_date: scheduled.date_next.iso8601 }, headers: TURBO
    end
    assert_redirected_to register_path
    assert_equal @date.advance(months: 1), scheduled.reload.date_next
    assert_equal [ 0, -10_000, -10_000 ], balances
  end

  # The audit's reference fixture (2026-11-23) in Budgetify terms: Checking
  # is the reference's "Cash" account (cleared -303.21, uncleared 25, working
  # -278.21); Savings is cleared 100, uncleared -55, working 45.
  def reference_fixture!
    @account.destroy!
    @account = Account.open!(budget: @budget, attributes: { "name" => "Checking", "type" => "checking", "balance" => -303_210 })
    @savings = Account.open!(budget: @budget, attributes: { "name" => "Savings", "type" => "savings", "balance" => 100_000 })
    writer = TransactionWriter.new(@budget)
    Transaction.transaction do
      writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601, "amount" => 25_000, "payee_name" => "Refund", "cleared" => "uncleared"))
      writer.persist_new!(writer.build("account_id" => @savings.public_id, "date" => Date.current.iso8601, "amount" => -55_000, "payee_name" => "Bike shop", "cleared" => "uncleared"))
    end
    assert_equal [ -303_210, 25_000, -278_210 ], balances
    assert_equal [ 100_000, -55_000, 45_000 ], savings_balances
  end

  def savings_balances
    @savings.reload
    [ @savings.cleared_balance, @savings.uncleared_balance, @savings.balance ]
  end

  def savings_register_path = users_budget_account_transactions_path(@budget.public_id, @savings.public_id)

  test "SCHED-04 Never [reference T]: Enter Now posts one occurrence and the row leaves the list; Undo restores it; a replay is refused" do
    reference_fixture!
    dec20 = Date.current.advance(days: 6)
    scheduled = create_schedule!(frequency: "never", date_first: dec20, date_next: dec20, payee: @budget.payees.create!(name: "TEST Recurrence"))
    get register_path, headers: TURBO
    assert_select "tr.data-table__row--scheduled", count: 1
    assert_select "form[action=?]", enter_path(scheduled), count: 1

    assert_difference -> { @budget.transactions.not_deleted.count }, 1 do
      post enter_path(scheduled), params: { expected_date: dec20.iso8601 }, headers: TURBO
    end
    assert_redirected_to register_path
    follow_redirect!(headers: TURBO.dup)
    assert_select "[role=status]", text: /Entered the scheduled transaction/
    assert_select "tr.data-table__row--scheduled", count: 0
    assert_select "tr.data-table__row:not(.data-table__row--scheduled) td[data-label=Payee]", text: "TEST Recurrence"
    assert scheduled.reload.deleted
    assert_equal dec20, scheduled.date_next
    transaction = @budget.transactions.not_deleted.order(:id).last
    assert_equal [ Date.current, -10_000, "uncleared" ], [ transaction.date, transaction.amount, transaction.cleared ]
    assert_equal [ -303_210, 15_000, -288_210 ], balances

    # A replay (double click, second tab) finds the entered row and gets an
    # alert, not a 404 and not a second posting.
    assert_no_difference -> { Transaction.count } do
      post enter_path(scheduled), params: { expected_date: dec20.iso8601 }, headers: TURBO
    end
    assert_redirected_to register_path
    follow_redirect!(headers: TURBO.dup)
    assert_select "[role=alert]", text: /already entered or deleted/
    assert_equal [ -303_210, 15_000, -288_210 ], balances

    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_not scheduled.reload.deleted
    assert_equal dec20, scheduled.date_next
    assert transaction.reload.deleted
    assert_equal [ -303_210, 25_000, -278_210 ], balances
    get register_path, headers: TURBO
    assert_select "tr.data-table__row--scheduled", count: 1
  end

  test "scheduled internal transfer [reference T]: Enter Now posts the pair, conserves the total and advances Dec 20 to Jan 5; Undo removes the pair" do
    reference_fixture!
    travel_to Date.new(2026, 11, 23) do
      dec20 = Date.new(2026, 12, 20)
      scheduled = create_schedule!(date_first: dec20, date_next: dec20, transfer_account: @savings, payee: @savings.transfer_payee, category: nil)
      get register_path, headers: TURBO
      assert_select "form[action=?]", enter_path(scheduled), count: 1

      assert_difference -> { @budget.transactions.not_deleted.count }, 2 do
        post enter_path(scheduled), params: { expected_date: "2026-12-20" }, headers: TURBO
      end
      assert_redirected_to register_path
      assert_equal Date.new(2027, 1, 5), scheduled.reload.date_next
      assert_equal [ -303_210, 15_000, -288_210 ], balances
      assert_equal [ 100_000, -45_000, 55_000 ], savings_balances
      assert_equal(-233_210, balances[2] + savings_balances[2], "the combined cash total is conserved")

      outflow = @account.transactions.not_deleted.order(:id).last
      inflow = outflow.transfer_transaction
      assert_equal [ Date.new(2026, 11, 23), -10_000, @savings.id, nil ], [ outflow.date, outflow.amount, outflow.transfer_account_id, outflow.category_id ]
      assert_equal [ @savings.id, Date.new(2026, 11, 23), 10_000, @account.id ], [ inflow.account_id, inflow.date, inflow.amount, inflow.transfer_account_id ]

      get register_path, headers: TURBO
      assert_select "tr.data-table__row--scheduled td[data-label=Date]", text: /2027-01-05 \(scheduled, Twice a month\)/
      get savings_register_path, headers: TURBO
      assert_select "tr.data-table__row:not(.data-table__row--scheduled) td[data-label=Inflow]", text: "$10.00"

      # Undo from the Savings register, as the reference did.
      post users_budget_undo_path(@budget.public_id), headers: TURBO
      assert outflow.reload.deleted
      assert inflow.reload.deleted
      assert_equal dec20, scheduled.reload.date_next
      assert_equal [ -303_210, 25_000, -278_210 ], balances
      assert_equal [ 100_000, -55_000, 45_000 ], savings_balances
    end
  end

  test "Enter Now on a deleted schedule of this account is an alert, not a 404; another account's is still a 404" do
    scheduled = create_schedule!(deleted: true)
    post enter_path(scheduled), params: { expected_date: scheduled.date_next.iso8601 }, headers: TURBO
    assert_redirected_to register_path
    follow_redirect!(headers: TURBO.dup)
    assert_select "[role=alert]", text: /already entered or deleted/
    other = @budget.accounts.create!(name: "Other", type: "checking")
    post enter_now_users_budget_account_scheduled_transaction_path(@budget.public_id, other.public_id, scheduled.public_id),
      params: { expected_date: scheduled.date_next.iso8601 }, headers: TURBO
    assert_response :not_found
    assert_equal 0, Transaction.count
  end
end
