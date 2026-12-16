require "test_helper"

# #61 UI slice 1: scheduled transactions on the account register - list,
# create, edit, delete and Undo of delete. Requirement vectors verified here:
# - SCHED-01 (T): saving a future twiceAMonth schedule changes no working
#   balance and posts no activity; the row lists on the register.
# - SCHED-02 (T): deleting removes the row, the working balance is unchanged,
#   and Undo restores the schedule exactly.
# Slice 3 adds Undo of create and edit, completing the SCHED-BOUNDARY-01/02
# undo chains (Undo Enter Now, then Undo the duplicate/date edit restores the
# original schedule and balances). Slice 4 adds transfer schedules ("To/From
# <account>", the API's transfer_account semantics); splits stay out of the
# editor, mirroring the API's refusal. The audit dates ran on 2026-11-23;
# these tests use dates relative to Date.current so the same checks hold on
# any day.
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

  # Server-side half of the closed-register rule: the register hides Add
  # Scheduled, and a direct visit or POST is refused too. An existing schedule
  # on the closed account stays editable and enterable as before. [engineering]
  test "a closed account refuses a new scheduled transaction on a direct visit or post" do
    @account.update!(closed: true)
    get new_path
    assert_redirected_to register_path
    assert_equal "A closed account can't take new scheduled transactions.", flash[:alert]

    assert_no_difference -> { @budget.scheduled_transactions.count } do
      post collection_path, params: valid_params, headers: TURBO
    end
    assert_redirected_to register_path
  end

  test "an existing schedule on a closed account can still be edited" do
    scheduled = create_schedule!
    @account.update!(closed: true)
    get edit_users_budget_account_scheduled_transaction_path(@budget.public_id, @account.public_id, scheduled.public_id)
    assert_response :success
  end

  test "a To/From payee saves a transfer schedule with no balance or activity effect" do
    savings = @budget.accounts.create!(name: "Savings", type: "checking")

    get new_path
    assert_response :success
    assert_select "datalist#scheduled_transaction_payee_options option[value='To/From Savings']"

    assert_no_difference -> { Transaction.count } do
      post collection_path, params: valid_params(payee: "To/From Savings", category_id: ""), headers: TURBO
    end
    assert_redirected_to register_path
    scheduled = @budget.scheduled_transactions.last
    assert_equal savings, scheduled.transfer_account
    assert_equal savings.transfer_payee, scheduled.payee
    assert_nil scheduled.category
    assert_equal 0, @account.reload.balance
    assert_equal 0, activity

    get register_path, headers: TURBO
    assert_select "tr.data-table__row--scheduled td", text: /Transfer : Savings/
  end

  test "closed accounts are not offered or matched for transfers" do
    closed = @budget.accounts.create!(name: "Old Savings", type: "checking")
    closed.update!(closed: true)

    get new_path
    assert_response :success
    assert_select "datalist#scheduled_transaction_payee_options option[value='To/From Old Savings']", count: 0

    assert_no_difference -> { ScheduledTransaction.count } do
      post collection_path, params: valid_params(payee: "To/From Old Savings"), headers: TURBO
    end
    assert_response :unprocessable_entity
    assert_select "div[role=alert] p", text: /no other open account with that name/
  end

  test "a To/From payee naming no account, or two accounts, is refused with nothing saved" do
    @budget.accounts.create!(name: "Savings", type: "checking")
    @budget.accounts.create!(name: "savings", type: "checking")

    assert_no_difference -> { ScheduledTransaction.count } do
      post collection_path, params: valid_params(payee: "To/From Nope"), headers: TURBO
    end
    assert_response :unprocessable_entity
    assert_select "div[role=alert] p", text: /no other open account with that name/

    assert_no_difference -> { ScheduledTransaction.count } do
      post collection_path, params: valid_params(payee: "To/From Savings"), headers: TURBO
    end
    assert_response :unprocessable_entity
    assert_select "div[role=alert] p", text: /would be ambiguous/
  end

  test "editing a schedule into a transfer and undoing restores payee, category and no transfer" do
    savings = @budget.accounts.create!(name: "Savings", type: "checking")
    scheduled = create_schedule!

    patch sched_path(scheduled), params: valid_params(payee: "To/From Savings", category_id: ""), headers: TURBO
    assert_equal [ savings.id, savings.transfer_payee.id, nil ], [ scheduled.reload.transfer_account_id, scheduled.payee_id, scheduled.category_id ]

    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_equal [ nil, @groceries.id ], [ scheduled.reload.transfer_account_id, scheduled.category_id ]
    assert_equal "Landlord", scheduled.payee.name

    post users_budget_redo_path(@budget.public_id), headers: TURBO
    assert_equal savings.id, scheduled.reload.transfer_account_id

    patch sched_path(scheduled), params: valid_params, headers: TURBO
    assert_nil scheduled.reload.transfer_account_id
    assert_equal "Landlord", scheduled.payee.name
  end

  test "a failed save on update leaves no payee, keeps the schedule and records no undo step" do
    scheduled = create_schedule!
    before = scheduled.attributes.slice(*UndoSnapshot::SCHED_FIELDS)
    original = ScheduledTransaction.instance_method(:save)
    ScheduledTransaction.define_method(:save) { |*| errors.add(:base, "forced failure"); false }
    begin
      assert_no_difference [ -> { @budget.payees.count }, -> { UndoStep.count } ] do
        patch sched_path(scheduled), params: valid_params(payee: "Brand New Payee", memo: "updated"), headers: TURBO
      end
      assert_response :unprocessable_entity
      assert_equal before, scheduled.reload.attributes.slice(*UndoSnapshot::SCHED_FIELDS)
    ensure
      ScheduledTransaction.define_method(:save, original)
    end
  end

  test "editing a split schedule is refused, not clobbered" do
    scheduled = create_schedule!(memo: "rent")
    scheduled.scheduled_sub_transactions.create!(amount: -10_000, category: @groceries)

    get sched_path(scheduled, :edit), headers: TURBO
    assert_redirected_to register_path

    patch sched_path(scheduled), params: valid_params(memo: "updated"), headers: TURBO
    assert_redirected_to register_path
    assert_equal "rent", scheduled.reload.memo
    follow_redirect!
    assert_select "p", text: /Split scheduled transactions can't be edited here/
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

  # Only adding is refused on a closed account; an existing schedule can still be
  # updated and deleted. [engineering]
  test "an existing schedule on a closed account can still be updated and deleted" do
    scheduled = create_schedule!
    @account.update!(closed: true)

    patch sched_path(scheduled), params: valid_params(memo: "changed"), headers: TURBO
    assert_redirected_to register_path
    assert_equal "changed", scheduled.reload.memo

    delete sched_path(scheduled), headers: TURBO
    assert_redirected_to register_path
    assert scheduled.reload.deleted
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

  # Reviewer caveat on slice 3: create/update wrap assign_and_save in an
  # outer transaction, so its inner transaction needs requires_new for the
  # Rollback to undo the payee creation instead of committing it.
  test "a failed save after payee creation leaves no payee, no schedule and no undo step" do
    original = ScheduledTransaction.instance_method(:save)
    ScheduledTransaction.define_method(:save) { |*| errors.add(:base, "forced failure"); false }
    begin
      assert_no_difference [ -> { @budget.payees.count }, -> { ScheduledTransaction.count }, -> { UndoStep.count } ] do
        post collection_path, params: valid_params(payee: "Brand New Payee"), headers: TURBO
      end
      assert_response :unprocessable_entity
    ensure
      ScheduledTransaction.define_method(:save, original)
    end
  end

  # The step's after-image guards the row: a later outside change makes Undo
  # of the edit refuse and change nothing (field-level stale check).
  test "Undo of an edit is refused after a later change to the same schedule" do
    scheduled = create_schedule!
    patch sched_path(scheduled), params: valid_params(memo: "updated"), headers: TURBO
    assert_equal "updated", scheduled.reload.memo

    scheduled.update!(memo: "changed elsewhere")
    steps = UndoStep.count
    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_equal "changed elsewhere", scheduled.reload.memo
    assert_equal steps, UndoStep.count
    assert_match(/Nothing was changed/, flash[:undo_status])
  end

  test "Undo of create soft-deletes the new schedule; Redo restores it" do
    post collection_path, params: valid_params, headers: TURBO
    scheduled = @budget.scheduled_transactions.last
    image = scheduled.attributes.slice(*UndoSnapshot::SCHED_FIELDS)
    get register_path, headers: TURBO
    assert_select "tr.data-table__row--scheduled", count: 1

    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert scheduled.reload.deleted
    get register_path, headers: TURBO
    assert_select "tr.data-table__row--scheduled", count: 0
    assert_select "p.shell-undo-status", text: /Undid adding the scheduled transaction/
    assert_equal 0, @account.reload.balance

    post users_budget_redo_path(@budget.public_id), headers: TURBO
    assert_not scheduled.reload.deleted
    assert_equal image, scheduled.attributes.slice(*UndoSnapshot::SCHED_FIELDS)
  end

  test "Undo of edit restores the previous values; Redo reapplies them" do
    scheduled = create_schedule!
    before = scheduled.attributes.slice(*UndoSnapshot::SCHED_FIELDS)
    new_date = Date.current.advance(months: 2, days: 3)
    patch sched_path(scheduled), params: valid_params(date: new_date.iso8601, memo: "updated", outflow: "25"), headers: TURBO
    assert_equal [ new_date, -25_000, "updated" ], [ scheduled.reload.date_next, scheduled.amount, scheduled.memo ]

    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_equal before, scheduled.reload.attributes.slice(*UndoSnapshot::SCHED_FIELDS)
    get register_path, headers: TURBO
    assert_select "p.shell-undo-status", text: /Undid the scheduled transaction edit/

    post users_budget_redo_path(@budget.public_id), headers: TURBO
    assert_equal [ new_date, -25_000, "updated" ], [ scheduled.reload.date_next, scheduled.amount, scheduled.memo ]
  end

  test "SCHED-BOUNDARY-01 chain: duplicate, Enter Now, Undo the entry, Undo the duplicate" do
    writer = TransactionWriter.new(@budget)
    Transaction.transaction { writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601, "amount" => -278_210, "cleared" => "cleared", "category_id" => @groceries.public_id)) }
    Transaction.transaction { writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601, "amount" => -25_000, "cleared" => "uncleared", "category_id" => @groceries.public_id)) }
    dec20 = Date.current.advance(days: 21)
    original = create_schedule!(date_first: dec20, date_next: dec20)
    base = [ @account.reload.cleared_balance, @account.uncleared_balance, @account.balance ]

    post collection_path, params: valid_params(date: dec20.iso8601), headers: TURBO
    duplicate = @budget.scheduled_transactions.order(:created_at).last
    assert_not_equal original.id, duplicate.id
    assert_equal base, [ @account.reload.cleared_balance, @account.uncleared_balance, @account.balance ]

    post enter_now_users_budget_account_scheduled_transaction_path(@budget.public_id, @account.public_id, duplicate.public_id), params: { expected_date: duplicate.date_next.iso8601 }, headers: TURBO
    assert_equal ScheduledTransaction.next_twice_a_month(dec20), duplicate.reload.date_next
    assert_equal dec20, original.reload.date_next
    assert_equal [ base[0], base[1] - 10_000, base[2] - 10_000 ], [ @account.reload.cleared_balance, @account.uncleared_balance, @account.balance ]

    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_equal dec20, duplicate.reload.date_next
    assert_equal base, [ @account.reload.cleared_balance, @account.uncleared_balance, @account.balance ]

    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert duplicate.reload.deleted
    assert_not original.reload.deleted
    assert_equal dec20, original.date_next
    assert_equal base, [ @account.reload.cleared_balance, @account.uncleared_balance, @account.balance ]
    assert_equal 1, @budget.scheduled_transactions.not_deleted.count
  end

  test "SCHED-BOUNDARY-02 chain: date edit, Enter Now, Undo the occurrence, Undo the date edit" do
    year = Date.current.year + 2
    year += 1 while Date.leap?(year)
    feb15 = Date.new(year, 2, 15)
    scheduled = create_schedule!
    original_image = scheduled.attributes.slice(*UndoSnapshot::SCHED_FIELDS)

    patch sched_path(scheduled), params: valid_params(date: feb15.iso8601), headers: TURBO
    assert_equal feb15, scheduled.reload.date_next
    assert_equal 0, @account.reload.balance

    post enter_now_users_budget_account_scheduled_transaction_path(@budget.public_id, @account.public_id, scheduled.public_id), params: { expected_date: scheduled.date_next.iso8601 }, headers: TURBO
    assert_equal Date.new(year, 2, 28), scheduled.reload.date_next
    assert_equal(-10_000, @account.reload.balance)

    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_equal feb15, scheduled.reload.date_next
    assert_equal 0, @account.reload.balance

    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_equal original_image, scheduled.reload.attributes.slice(*UndoSnapshot::SCHED_FIELDS)
    assert_equal 0, @budget.transactions.not_deleted.count
    assert_equal 0, @account.reload.balance
  end

  test "an inflow saves as a positive amount" do
    post collection_path, params: valid_params(outflow: "", inflow: "100+20"), headers: TURBO
    assert_equal 120_000, @budget.scheduled_transactions.last.amount
    assert_equal 0, @account.reload.balance
  end

  # #406: these dates used to be refused. They now post that occurrence; see
  # scheduled_dates_test.rb for the dates it leaves behind, Undo and Redo.
  test "a past or today date saves the schedule and posts that occurrence" do
    [ Date.current, Date.current - 1 ].each do |date|
      assert_difference [ -> { ScheduledTransaction.count }, -> { Transaction.count } ], 1 do
        post collection_path, params: valid_params(date: date.iso8601), headers: TURBO
      end
      assert_redirected_to register_path
      assert_equal date, @budget.transactions.order(:id).last.date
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

  test "editing a transfer schedule whose target was later closed keeps the unchanged target valid" do
    savings = @budget.accounts.create!(name: "Savings", type: "savings")
    scheduled = create_schedule!(payee: savings.transfer_payee, transfer_account: savings, category: nil)
    savings.update!(closed: true)

    patch sched_path(scheduled), params: valid_params(payee: "To/From Savings", category_id: "", memo: "edited"), headers: TURBO
    assert_redirected_to register_path
    assert_equal "edited", scheduled.reload.memo
    assert_equal savings, scheduled.transfer_account

    other = @budget.accounts.create!(name: "Old Brokerage", type: "checking")
    other.update!(closed: true)
    patch sched_path(scheduled), params: valid_params(payee: "To/From Old Brokerage", category_id: ""), headers: TURBO
    assert_response :unprocessable_entity
    assert_equal savings, scheduled.reload.transfer_account
  end

  # SCHED-04 [reference, observed 2026-11-29]: editing a Monthly schedule to
  # Nov 25 (five days back) posted one uncleared transaction dated Nov 25 and
  # moved the schedule to Dec 25. Only that shape is allowed; the rest keeps
  # the future-date rule.
  test "SCHED-04 editing a schedule to a past date enters that one occurrence dated that day and advances one step" do
    scheduled = create_schedule!(frequency: "monthly")
    past = Date.current - 5
    assert_difference -> { Transaction.count }, 1 do
      patch sched_path(scheduled), params: valid_params(date: past.iso8601, frequency: "monthly").merge(expected_date: @date.iso8601), headers: TURBO
    end
    assert_redirected_to register_path
    scheduled.reload
    assert_equal [ past, past.advance(months: 1) ], [ scheduled.date_first, scheduled.date_next ]
    entered = @account.transactions.order(:created_at).last
    assert_equal [ past, -10_000, "uncleared" ], [ entered.date, entered.amount, entered.cleared ]
    assert_equal [ 0, -10_000, -10_000 ], [ @account.reload.cleared_balance, @account.uncleared_balance, @account.balance ]

    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_equal 0, @account.reload.balance
    assert_equal [ @date, @date ], [ scheduled.reload.date_first, scheduled.date_next ]
  end

  test "SCHED-04 a replayed identical past-date PATCH posts nothing the second time" do
    scheduled = create_schedule!(frequency: "monthly")
    params = valid_params(date: (Date.current - 5).iso8601, frequency: "monthly").merge(expected_date: @date.iso8601)
    patch sched_path(scheduled), params: params, headers: TURBO
    assert_redirected_to register_path
    assert_no_difference [ -> { Transaction.count }, -> { @account.reload.balance }, -> { scheduled.reload.date_next } ] do
      patch sched_path(scheduled), params: params, headers: TURBO
    end
    assert_redirected_to register_path
    assert_match(/already entered or has changed/, flash[:alert])
    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_equal 0, @account.reload.balance
    assert_equal [ @date, @date ], [ scheduled.reload.date_first, scheduled.date_next ]
  end

  test "SCHED-04 a past-date PATCH without the loaded date is refused" do
    scheduled = create_schedule!(frequency: "monthly")
    assert_no_difference -> { Transaction.count } do
      patch sched_path(scheduled), params: valid_params(date: (Date.current - 5).iso8601, frequency: "monthly"), headers: TURBO
    end
    assert_equal @date, scheduled.reload.date_next
  end

  # [reference: scheduled/validation/past_date_no_amount.json], #406.
  test "SCHED-04 creating a schedule with a past date posts one unapproved row" do
    past = Date.current - 5
    assert_difference [ -> { ScheduledTransaction.count }, -> { Transaction.count } ], 1 do
      post collection_path, params: valid_params(date: past.iso8601, frequency: "monthly"), headers: TURBO
    end
    assert_redirected_to register_path
    row = @account.transactions.sole
    assert_equal [ past, false ], [ row.date, row.approved ]
  end

  test "SCHED-04 redo re-applies the past-date entry after an undo" do
    scheduled = create_schedule!(frequency: "monthly")
    past = Date.current - 5
    patch sched_path(scheduled), params: valid_params(date: past.iso8601, frequency: "monthly").merge(expected_date: @date.iso8601), headers: TURBO
    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_equal 0, @account.reload.balance
    post users_budget_redo_path(@budget.public_id), headers: TURBO
    assert_equal(-10_000, @account.reload.balance)
    assert_equal [ past, past.advance(months: 1) ], [ scheduled.reload.date_first, scheduled.date_next ]
    assert_equal 1, @account.transactions.where(date: past).count
  end

  # #406: the shapes the first slice refused (never, several missed dates,
  # today, a transfer) now follow the posting job's rule: one row dated the
  # chosen day, then the first occurrence after today [engineering].
  [ [ "never", 5 ], [ "daily", 5 ], [ "monthly", 0 ], [ "monthly", 5, "To/From Savings" ] ].each do |frequency, days, payee|
    test "SCHED-04 editing to #{frequency}, #{days} days back#{", as a transfer" if payee}, posts one occurrence" do
      @budget.accounts.create!(name: "Savings", type: "savings")
      scheduled = create_schedule!(frequency: "monthly")
      date = Date.current - days
      assert_difference -> { @account.transactions.count }, 1 do
        patch sched_path(scheduled), params: valid_params(date: date.iso8601, frequency: frequency, payee: payee || "Landlord", category_id: payee ? "" : @groceries.public_id).merge(expected_date: @date.iso8601), headers: TURBO
      end
      assert_redirected_to register_path
      assert_equal date, @account.transactions.sole.date
      scheduled.reload
      if frequency == "never"
        assert scheduled.deleted
      else
        assert_equal ScheduledTransaction.step_after(frequency, date, Date.current), scheduled.date_next
      end
    end
  end
end
