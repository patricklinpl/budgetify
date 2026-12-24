require "test_helper"

# #406 and #427: a future date in Add Transaction saves a one-time schedule, a
# schedule saved with a date of today or earlier posts that occurrence, and an
# edit that leaves the date as shown (whatever else changes, frequency included) keeps the schedule's
# dates. Today is pinned to Dec 15, 2026, the day of the YNAB recordings.
class ScheduledDatesTest < ActionDispatch::IntegrationTest
  TURBO = { "X-Turbo-Request-Id" => "t1" }.freeze
  TODAY = Date.new(2026, 12, 15)

  setup do
    travel_to TODAY
    @user = User.create!(email_address: "scheduled-dates@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Dates plan")
    @account = @budget.accounts.create!(name: "Checking", type: "checking")
    group = @budget.category_groups.create!(name: "Everyday")
    @groceries = group.categories.create!(budget: @budget, name: "Groceries")
    get register_path
  end

  def register_path(account = @account) = users_budget_account_transactions_path(@budget.public_id, account.public_id)
  def add_path(account = @account) = users_budget_account_transactions_path(@budget.public_id, account.public_id)
  def collection_path = users_budget_account_scheduled_transactions_path(@budget.public_id, @account.public_id)
  def sched_path(scheduled) = users_budget_account_scheduled_transaction_path(@budget.public_id, @account.public_id, scheduled.public_id)

  def add(date, account: @account, extra: {}, **fields)
    post add_path(account), params: { transaction: { date: date.to_s, payee: "Corner Shop", category_id: @groceries.public_id, memo: "beans", outflow: "5", inflow: "" }.merge(fields) }.merge(extra), headers: TURBO
  end

  def form(date, frequency = "monthly", **fields)
    { scheduled_transaction: { date: date.to_s, frequency: frequency, payee: "Landlord", category_id: @groceries.public_id, memo: "rent", outflow: "10", inflow: "" }.merge(fields) }
  end

  def schedule(first, frequency = "monthly", extra: {}, **fields)
    post collection_path, params: form(first, frequency, **fields).merge(extra), headers: TURBO
  end

  def edit_schedule(scheduled, date, frequency = scheduled.frequency, expected: scheduled.date_next, **fields)
    patch sched_path(scheduled), params: form(date, frequency, **fields).merge(expected_date: expected.to_s), headers: TURBO
  end

  def create_schedule!(first, next_date = first, frequency = "monthly", **attributes)
    @budget.scheduled_transactions.create!({ account: @account, date_first: first, date_next: next_date, frequency: frequency, amount: -10_000,
      payee: @budget.payees.find_or_create_by!(name: "Landlord"), category: @groceries, memo: "rent" }.merge(attributes))
  end

  def undo = post(users_budget_undo_path(@budget.public_id), headers: TURBO)
  def redo_step = post(users_budget_redo_path(@budget.public_id), headers: TURBO)
  def rows = @budget.transactions.not_deleted
  def schedules = @budget.scheduled_transactions.not_deleted
  def dates(scheduled) = [ scheduled.reload.date_first, scheduled.date_next ]

  def money
    @account.reload
    activity = @groceries.month_categories.sum(:activity)
    ready = MonthSerializer.new(@budget, TODAY.beginning_of_month).as_json.fetch(:to_be_budgeted)
    [ @account.cleared_balance, @account.uncleared_balance, @account.balance, activity, ready ]
  end

  # --- Add Transaction with a future date ---

  test "a future date saves a one-time schedule and moves no money [reference: transactions/add/future_dated.json]" do
    before = money
    assert_no_difference -> { Transaction.count } do
      add TODAY + 5
    end
    assert_redirected_to register_path
    assert_equal "Transaction saved under Scheduled Transactions.", flash[:notice]
    scheduled = schedules.sole
    assert_equal [ "never", TODAY + 5, TODAY + 5, -5_000, "beans", "Corner Shop", @groceries.id, @account.id, nil, nil ],
      [ scheduled.frequency, scheduled.date_first, scheduled.date_next, scheduled.amount, scheduled.memo, scheduled.payee.name, scheduled.category_id, scheduled.account_id, scheduled.transfer_account_id, scheduled.flag_color ]
    assert_equal before, money
  end

  test "Undo removes the one-time schedule and Redo restores it" do
    add TODAY + 5
    scheduled = schedules.sole
    undo
    assert scheduled.reload.deleted
    redo_step
    assert_not scheduled.reload.deleted
    assert_equal TODAY + 5, scheduled.date_next
  end

  test "tomorrow is scheduled; today and yesterday are posted" do
    add TODAY + 1
    assert_equal [ 1, 0 ], [ schedules.count, rows.count ]
    add TODAY
    add TODAY - 1
    assert_equal [ 1, 2 ], [ schedules.count, rows.count ]
  end

  test "the one-time schedule posts when its date arrives" do
    add TODAY + 5
    travel_to TODAY + 5
    ScheduledPosting.run!
    assert_equal [ TODAY + 5, -5_000 ], rows.sole.then { |row| [ row.date, row.amount ] }
    assert_empty schedules
  end

  test "Save and add another schedules it and keeps the date [reference]" do
    add TODAY + 5, extra: { commit_action: "another" }
    assert_redirected_to new_users_budget_account_transaction_path(@budget.public_id, @account.public_id, date: (TODAY + 5).iso8601)
    assert_equal "Transaction saved under Scheduled Transactions.", flash[:notice]
    assert_equal [ 1, 0 ], [ schedules.count, rows.count ]
  end

  test "a future transfer saves a transfer schedule with no category" do
    savings = @budget.accounts.create!(name: "Savings", type: "savings")
    add TODAY + 5, payee: "To/From Savings", category_id: ""
    scheduled = schedules.sole
    assert_equal [ savings.id, savings.transfer_payee.id, nil ], [ scheduled.transfer_account_id, scheduled.payee_id, scheduled.category_id ]
    assert_equal [ 0, 0 ], [ @account.reload.balance, savings.reload.balance ]
  end

  test "a future card purchase and a future card payment are scheduled" do
    card = @budget.accounts.create!(name: "Visa", type: "creditCard")
    add TODAY + 5, account: card
    add TODAY + 6, payee: "To/From Visa", category_id: ""
    purchase, payment = schedules.order(:date_next).to_a
    assert_equal [ card.id, @groceries.id ], [ purchase.account_id, purchase.category_id ]
    assert_equal [ @account.id, card.id, nil ], [ payment.account_id, payment.transfer_account_id, payment.category_id ]
    assert_equal [ 0, 0 ], [ @account.reload.balance, card.reload.balance ]
  end

  test "five years ahead is allowed and one day more is refused" do
    add TODAY.advance(years: 5)
    assert_equal 1, schedules.count
    add TODAY.advance(years: 5, days: 1)
    assert_response :unprocessable_entity
    assert_select "[role=alert]", text: /no more than five years ahead/
    assert_equal 1, schedules.count
  end

  test "the same Add Transaction form posted twice saves one schedule [engineering]" do
    2.times do
      add TODAY + 5, extra: { submission_id: "form-1" }
      assert_redirected_to register_path
    end
    assert_equal 1, @budget.scheduled_transactions.count
    add TODAY + 5, extra: { submission_id: "form-2" }
    assert_equal 2, schedules.count
  end

  test "a validation error on a future date keeps what was typed and saves nothing" do
    assert_no_difference -> { Payee.count } do
      add TODAY + 5, outflow: "abc"
    end
    assert_response :unprocessable_entity
    assert_select "input[name='transaction[date]'][value=?]", (TODAY + 5).iso8601
    assert_select "input[name='transaction[payee]'][value=?]", "Corner Shop"
    assert_select "input[name='transaction[outflow]'][value=?]", "abc"
    assert_empty schedules
  end

  test "a closed account refuses a future-dated add" do
    @account.update!(closed: true)
    add TODAY + 5
    assert_redirected_to register_path
    assert_empty schedules
  end

  test "another user's plan is a 404 for a future-dated add" do
    other = PlanLifecycle.create_plan(User.create!(email_address: "other-dates@example.com", password: "password123"), name: "Other")
    account = other.accounts.create!(name: "Theirs", type: "checking")
    post users_budget_account_transactions_path(other.public_id, account.public_id), params: { transaction: { date: (TODAY + 5).iso8601, outflow: "5" } }, headers: TURBO
    assert_response :not_found
    assert_not other.scheduled_transactions.exists?
  end

  test "editing an existing transaction to a future date stays refused [unverified in YNAB]" do
    add TODAY
    row = rows.sole
    patch users_budget_account_transaction_path(@budget.public_id, @account.public_id, row.public_id),
      params: { transaction: { date: (TODAY + 1).iso8601, payee: "Corner Shop", category_id: @groceries.public_id, memo: "beans", outflow: "5", inflow: "" } }, headers: TURBO
    assert_response :unprocessable_entity
    assert_select "[role=alert]", text: /cannot be in the future/
    assert_equal TODAY, row.reload.date
    assert_empty schedules
  end

  test "the v1 API writer still refuses a future date [engineering: public contract]" do
    error = assert_raises(TransactionWriter::Invalid) do
      TransactionWriter.new(@budget).build("account_id" => @account.public_id, "date" => (TODAY + 1).iso8601, "amount" => -5_000)
    end
    assert_equal TransactionWriter::FUTURE_DATE, error.message
  end

  # --- a new schedule dated today or earlier ---

  test "monthly from Nov 1 saved on Dec 15 posts one Nov 1 row and runs next on Jan 1 [reference: scheduled/validation/past_date_no_amount.json]" do
    schedule Date.new(2026, 11, 1)
    assert_redirected_to register_path
    row = rows.sole
    assert_equal [ Date.new(2026, 11, 1), -10_000, "uncleared", false, "rent", @groceries.id ], [ row.date, row.amount, row.cleared, row.approved, row.memo, row.category_id ]
    assert_equal [ Date.new(2026, 11, 1), Date.new(2027, 1, 1) ], dates(schedules.sole)
    assert_equal(-10_000, @account.reload.balance)
  end

  test "today posts at once, as the hourly job would [engineering]" do
    schedule TODAY
    assert_equal [ TODAY, false ], rows.sole.then { |row| [ row.date, row.approved ] }
    assert_equal [ TODAY, Date.new(2027, 1, 15) ], dates(schedules.sole)
    ScheduledPosting.run!(on: TODAY)
    assert_equal 1, rows.count
  end

  test "yesterday posts at once and tomorrow posts nothing" do
    schedule TODAY + 1
    assert_empty rows
    schedule TODAY - 1
    assert_equal [ TODAY - 1 ], rows.pluck(:date)
  end

  RANGE_MESSAGE = "The date must be within the last five years and no more than five years ahead."

  test "five years back is allowed and one day more is refused [engineering]" do
    schedule TODAY.advance(years: -5), "yearly"
    assert_equal [ TODAY.advance(years: -5) ], rows.pluck(:date)
    assert_equal Date.new(2027, 12, 15), schedules.sole.date_next
    assert_no_difference [ -> { Transaction.count }, -> { ScheduledTransaction.count }, -> { UndoStep.count } ] do
      schedule TODAY.advance(years: -5, days: -1), "yearly"
    end
    assert_response :unprocessable_entity
    assert_select "[role=alert]", text: /#{RANGE_MESSAGE}/
  end

  [ "-999999-01-01", "9999-12-31", "0000-01-01", "2026-02-30", "+12026-01-01" ].each do |crafted|
    message = crafted == "2026-02-30" ? "The date is not valid" : RANGE_MESSAGE

    test "a new schedule dated #{crafted} is refused quickly and nothing is saved [engineering]" do
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert_no_difference [ -> { Transaction.count }, -> { ScheduledTransaction.count }, -> { Payee.count }, -> { UndoStep.count } ] do
        schedule crafted, "daily", payee: "Brand New"
      end
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2
      assert_response :unprocessable_entity
      assert_select "[role=alert]", text: /#{message}/
    end

    test "editing a schedule to #{crafted} is refused quickly and nothing is saved [engineering]" do
      scheduled = create_schedule!(TODAY + 10)
      before = scheduled.reload.attributes
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      assert_no_difference [ -> { Transaction.count }, -> { Payee.count }, -> { UndoStep.count } ] do
        edit_schedule scheduled, crafted, "daily", payee: "Brand New"
      end
      assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2
      assert_response :unprocessable_entity
      assert_select "[role=alert]", text: /#{message}/
      assert_equal before, scheduled.reload.attributes
    end

    test "Add Transaction dated #{crafted} saves no schedule [engineering]" do
      assert_no_difference -> { ScheduledTransaction.count } do
        add crafted
      end
    end
  end

  test "an edit that leaves an old date and its frequency untouched is allowed [engineering]" do
    scheduled = create_schedule!(Date.new(2015, 3, 1), Date.new(2015, 3, 1))
    edit_schedule scheduled, Date.new(2015, 3, 1), memo: "new memo"
    assert_redirected_to register_path
    assert_equal "new memo", scheduled.reload.memo
    assert_equal [ Date.new(2015, 3, 1), Date.new(2015, 3, 1) ], dates(scheduled)
    assert_empty rows
  end

  test "changing the frequency of a schedule whose date is older than five years is refused [engineering]" do
    scheduled = create_schedule!(Date.new(2015, 3, 1), Date.new(2015, 3, 1))
    edit_schedule scheduled, Date.new(2015, 3, 1), "daily"
    assert_response :unprocessable_entity
    assert_select "[role=alert]", text: /#{RANGE_MESSAGE}/
    assert_equal "monthly", scheduled.reload.frequency
    assert_empty rows
  end

  test "Jan 31 monthly with many missed dates posts once and keeps the month end" do
    schedule Date.new(2026, 1, 31)
    assert_equal [ Date.new(2026, 1, 31) ], rows.pluck(:date)
    assert_equal [ Date.new(2026, 1, 31), Date.new(2026, 12, 31) ], dates(schedules.sole)
  end

  test "twice a month with several missed dates posts once and lands on its own days" do
    schedule Date.new(2026, 10, 5), "twiceAMonth"
    assert_equal [ Date.new(2026, 10, 5) ], rows.pluck(:date)
    assert_equal [ Date.new(2026, 10, 5), Date.new(2026, 12, 20) ], dates(schedules.sole)
  end

  test "a never schedule dated in the past posts its row and leaves no schedule in the list" do
    schedule TODAY - 3, "never"
    assert_equal [ TODAY - 3 ], rows.pluck(:date)
    assert_empty schedules
    get register_path
    assert_select "tr.data-table__row--scheduled", count: 0
  end

  [ [ "monthly", Date.new(2026, 11, 1), Date.new(2027, 1, 1) ], [ "never", Date.new(2026, 11, 1), nil ] ].each do |frequency, first, following|
    test "one Undo removes the row and the #{frequency} schedule, and Redo restores both [engineering]" do
      assert_difference -> { UndoStep.count }, 1 do
        schedule first, frequency
      end
      row = rows.sole
      scheduled = @budget.scheduled_transactions.sole
      undo
      assert row.reload.deleted
      assert scheduled.reload.deleted
      assert_equal 0, @account.reload.balance
      redo_step
      assert_not row.reload.deleted
      assert_equal following.nil?, scheduled.reload.deleted
      assert_equal following, scheduled.date_next if following
      assert_equal(-10_000, @account.reload.balance)
    end
  end

  test "a past-dated transfer schedule posts the unapproved pair; Undo and Redo move both sides" do
    savings = @budget.accounts.create!(name: "Savings", type: "savings")
    schedule TODAY - 3, payee: "To/From Savings", category_id: ""
    assert_equal [ [ -10_000, false ], [ 10_000, false ] ], rows.order(:amount).pluck(:amount, :approved)
    undo
    assert_equal [ 0, 0, 0 ], [ rows.count, @account.reload.balance, savings.reload.balance ]
    assert_empty schedules
    redo_step
    assert_equal [ 2, -10_000, 10_000 ], [ rows.count, @account.reload.balance, savings.reload.balance ]
  end

  test "a past-dated schedule on a card account posts an uncleared row there" do
    @account.update!(type: "creditCard")
    schedule TODAY - 3
    assert_equal [ [ @account.id, TODAY - 3, "uncleared", false ] ], rows.where(opening_balance: false).pluck(:account_id, :date, :cleared, :approved)
  end

  test "the same new-schedule form posted twice posts one row [engineering]" do
    2.times do
      schedule TODAY - 3, extra: { submission_id: "form-1" }
      assert_redirected_to register_path
    end
    assert_equal [ 1, 1 ], [ rows.count, @budget.scheduled_transactions.count ]
    assert_equal(-10_000, @account.reload.balance)
  end

  test "monthly from Nov 1 with no amount posts a 0.00 row [reference: scheduled/validation/past_date_no_amount.json]" do
    schedule Date.new(2026, 11, 1), outflow: "", inflow: ""
    assert_redirected_to register_path
    assert_equal [ [ Date.new(2026, 11, 1), 0, false ] ], rows.pluck(:date, :amount, :approved)
    assert_equal [ Date.new(2026, 11, 1), Date.new(2027, 1, 1) ], dates(schedules.sole)
    assert_equal 0, schedules.sole.amount
  end

  test "an amount that is not valid is refused, and errors keep what was typed [engineering]" do
    schedule TODAY - 3, outflow: "abc", memo: "typed memo"
    assert_response :unprocessable_entity
    assert_select "input[name='scheduled_transaction[date]'][value=?]", (TODAY - 3).iso8601
    assert_select "input[name='scheduled_transaction[memo]'][value=?]", "typed memo"
    assert_select "input[name='scheduled_transaction[outflow]'][value=?]", "abc"
    assert_empty rows
    assert_empty schedules
  end

  test "a failure while posting rolls back the schedule, the payee and the Undo step" do
    original = TransactionWriter.instance_method(:persist_new!)
    # Another test file prepends a module to TransactionWriter; restore the class's own method.
    original = original.super_method until original.owner == TransactionWriter
    TransactionWriter.define_method(:persist_new!) { |*, **| raise TransactionWriter::Invalid, "forced failure" }
    begin
      assert_no_difference [ -> { Payee.count }, -> { ScheduledTransaction.count }, -> { UndoStep.count } ] do
        schedule TODAY - 3, payee: "Brand New"
      end
      assert_response :unprocessable_entity
      assert_select "[role=alert]", text: /forced failure/
      assert_select "input[name='scheduled_transaction[payee]'][value=?]", "Brand New"
    ensure
      TransactionWriter.define_method(:persist_new!, original)
    end
  end

  # --- one form, sent again ---

  ALREADY = "This form was already submitted. Nothing more was saved."
  FORMS = {
    "Add Transaction" => [ ->(t, **fields) { t.add(TODAY + 5, extra: { submission_id: "form-1" }, **fields) }, "Transaction saved under Scheduled Transactions." ],
    "new schedule" => [ ->(t, **fields) { t.schedule(TODAY + 5, extra: { submission_id: "form-1" }, **fields) }, "Scheduled transaction saved." ]
  }.freeze

  FORMS.each do |name, (send_form, saved)|
    changes = { "amount" => { outflow: "7" }, "payee" => { payee: "Another Payee" }, "category" => { category_id: "" }, "memo" => { memo: "changed" } }
    changes.each do |what, fields|
      test "#{name}: the same form sent again with a changed #{what} saves its own schedule [engineering]" do
        send_form.call(self)
        send_form.call(self, **fields)
        assert_equal saved, flash[:notice]
        assert_nil flash[:alert]
        assert_equal 2, schedules.count
        send_form.call(self, **fields)
        assert_equal 2, schedules.count
      end
    end

    test "#{name}: the same request twice saves once and is answered as saved both times [engineering]" do
      2.times do
        send_form.call(self)
        assert_equal saved, flash[:notice]
      end
      assert_equal 1, @budget.scheduled_transactions.count
    end

    test "#{name}: the same amount written another way is the same request [engineering]" do
      send_form.call(self, outflow: "5")
      send_form.call(self, outflow: "5.00")
      assert_equal 1, @budget.scheduled_transactions.count
    end

    test "#{name}: the same request after Undo saves nothing and says so [engineering]" do
      send_form.call(self)
      undo
      assert_no_difference [ -> { ScheduledTransaction.count }, -> { Transaction.count }, -> { Payee.count }, -> { UndoStep.count } ] do
        send_form.call(self)
      end
      assert_redirected_to register_path
      assert_equal ALREADY, flash[:alert]
      assert_nil flash[:notice]
      assert_empty schedules
    end

    test "#{name}: the same request after the schedule was deleted saves nothing and says so [engineering]" do
      send_form.call(self)
      delete sched_path(schedules.sole), headers: TURBO
      get register_path
      assert_no_difference -> { ScheduledTransaction.count } do
        send_form.call(self)
      end
      assert_equal ALREADY, flash[:alert]
      assert_nil flash[:notice]
      assert_empty schedules
    end
  end

  test "Add Transaction: the same form sent again with a changed date saves its own schedule [engineering]" do
    [ TODAY + 5, TODAY + 6 ].each { |date| add date, extra: { submission_id: "form-1" } }
    assert_equal [ TODAY + 5, TODAY + 6 ], schedules.order(:date_next).pluck(:date_next)
  end

  test "Add Transaction: the same form sent again from another account saves its own schedule [engineering]" do
    other = @budget.accounts.create!(name: "Spare", type: "checking")
    add TODAY + 5, extra: { submission_id: "form-1" }
    add TODAY + 5, account: other, extra: { submission_id: "form-1" }
    assert_equal [ @account.id, other.id ].sort, schedules.pluck(:account_id).sort
  end

  test "new schedule: the same form sent again with a changed date or frequency saves its own schedule [engineering]" do
    schedule TODAY + 5, extra: { submission_id: "form-1" }
    schedule TODAY + 6, extra: { submission_id: "form-1" }
    schedule TODAY + 5, "weekly", extra: { submission_id: "form-1" }
    assert_equal [ [ TODAY + 5, "monthly" ], [ TODAY + 5, "weekly" ], [ TODAY + 6, "monthly" ] ], schedules.pluck(:date_next, :frequency).sort
  end

  test "new schedule: the same form sent again from another account saves its own schedule [engineering]" do
    other = @budget.accounts.create!(name: "Spare", type: "checking")
    schedule TODAY + 5, extra: { submission_id: "form-1" }
    post users_budget_account_scheduled_transactions_path(@budget.public_id, other.public_id), params: form(TODAY + 5).merge(submission_id: "form-1"), headers: TURBO
    assert_equal [ @account.id, other.id ].sort, schedules.pluck(:account_id).sort
  end

  test "new schedule: a past-dated one-time schedule sent twice posts once and then says so [engineering]" do
    schedule TODAY - 3, "never", extra: { submission_id: "form-1" }
    assert_equal "Scheduled transaction saved.", flash[:notice]
    get register_path
    assert_no_difference [ -> { ScheduledTransaction.count }, -> { Transaction.count }, -> { UndoStep.count } ] do
      schedule TODAY - 3, "never", extra: { submission_id: "form-1" }
    end
    assert_equal ALREADY, flash[:alert]
    assert_nil flash[:notice]
    assert_equal(-10_000, @account.reload.balance)
  end

  test "Add Transaction: without a submission_id each request saves [engineering]" do
    2.times { add TODAY + 5 }
    assert_equal 2, schedules.count
  end

  test "new schedule: without a submission_id each request saves [engineering]" do
    2.times { schedule TODAY + 5 }
    assert_equal 2, schedules.count
  end

  test "Save and add another: a repeat saves once, a changed repeat saves again, and a repeat after Undo says so [engineering]" do
    another = { submission_id: "form-1", commit_action: "another" }
    2.times do
      add TODAY + 5, extra: another
      follow_redirect!
      assert_select "[role=status]", text: "Transaction saved under Scheduled Transactions."
      assert_select "[role=alert]", text: ALREADY, count: 0
    end
    assert_equal 1, schedules.count
    add TODAY + 5, extra: another, outflow: "7"
    assert_equal 2, schedules.count
    undo
    add TODAY + 5, extra: another, outflow: "7"
    assert_redirected_to new_users_budget_account_transaction_path(@budget.public_id, @account.public_id, date: (TODAY + 5).iso8601)
    assert_equal ALREADY, flash[:alert]
    assert_nil flash[:notice]
    follow_redirect!
    assert_select "[role=alert]", text: ALREADY
    assert_select "[role=status]", text: "Transaction saved under Scheduled Transactions.", count: 0
    assert_equal 1, schedules.count
  end

  test "another user's plan is a 404 for a new or edited schedule" do
    other = PlanLifecycle.create_plan(User.create!(email_address: "other-dates@example.com", password: "password123"), name: "Other")
    account = other.accounts.create!(name: "Theirs", type: "checking")
    theirs = other.scheduled_transactions.create!(account: account, date_first: TODAY + 3, date_next: TODAY + 3, frequency: "monthly", amount: -1_000)
    post users_budget_account_scheduled_transactions_path(other.public_id, account.public_id), params: form(TODAY - 3), headers: TURBO
    assert_response :not_found
    patch users_budget_account_scheduled_transaction_path(other.public_id, account.public_id, theirs.public_id), params: form(TODAY - 3).merge(expected_date: (TODAY + 3).iso8601), headers: TURBO
    assert_response :not_found
    assert_not other.transactions.exists?
    assert_equal TODAY + 3, theirs.reload.date_next
  end

  # --- editing a schedule to today or earlier ---

  test "editing to Nov 1 posts one unapproved row and runs next on Jan 1, past the missed Dec 1" do
    scheduled = create_schedule!(TODAY + 10)
    edit_schedule scheduled, Date.new(2026, 11, 1)
    assert_redirected_to register_path
    assert_equal [ Date.new(2026, 11, 1), false ], rows.sole.then { |row| [ row.date, row.approved ] }
    assert_equal [ Date.new(2026, 11, 1), Date.new(2027, 1, 1) ], dates(scheduled)
  end

  test "editing twice a month back over several dates posts once" do
    scheduled = create_schedule!(TODAY + 10, TODAY + 10, "twiceAMonth")
    edit_schedule scheduled, Date.new(2026, 10, 5)
    assert_equal [ Date.new(2026, 10, 5) ], rows.pluck(:date)
    assert_equal [ Date.new(2026, 10, 5), Date.new(2026, 12, 20) ], dates(scheduled)
  end

  test "Undo of a past-date edit removes the row and restores both dates; Redo reapplies both" do
    scheduled = create_schedule!(Date.new(2026, 1, 31), Date.new(2026, 12, 31))
    edit_schedule scheduled, Date.new(2026, 11, 1)
    undo
    assert_empty rows
    assert_equal [ Date.new(2026, 1, 31), Date.new(2026, 12, 31) ], dates(scheduled)
    assert_equal 0, @account.reload.balance
    redo_step
    assert_equal [ Date.new(2026, 11, 1) ], rows.pluck(:date)
    assert_equal [ Date.new(2026, 11, 1), Date.new(2027, 1, 1) ], dates(scheduled)
  end

  test "editing to never and a past date posts the row and leaves no schedule" do
    scheduled = create_schedule!(TODAY + 10)
    edit_schedule scheduled, TODAY - 2, "never"
    assert_equal [ TODAY - 2 ], rows.pluck(:date)
    assert scheduled.reload.deleted
    undo
    assert_empty rows
    assert_equal [ false, "monthly", TODAY + 10 ], [ scheduled.reload.deleted, scheduled.frequency, scheduled.date_next ]
  end

  %i[account transfer_account].each do |which|
    test "editing to a past date is refused when the #{which.to_s.humanize(capitalize: false)} is closed" do
      savings = @budget.accounts.create!(name: "Savings", type: "savings")
      scheduled = create_schedule!(TODAY + 10, payee: savings.transfer_payee, transfer_account: savings, category: nil)
      (which == :account ? @account : savings).update!(closed: true)
      assert_no_difference [ -> { Transaction.count }, -> { UndoStep.count } ] do
        edit_schedule scheduled, TODAY - 2, payee: "To/From Savings", category_id: "", memo: "typed memo"
      end
      assert_response :unprocessable_entity
      assert_select "[role=alert]", text: /is closed, so it cannot be entered/
      assert_select "input[name='scheduled_transaction[memo]'][value=?]", "typed memo"
      assert_select "input[name=expected_date][value=?]", (TODAY + 10).iso8601
      assert_equal [ TODAY + 10, TODAY + 10 ], dates(scheduled)
      assert_equal "rent", scheduled.memo
    end
  end

  test "the same past-date edit posted twice posts one row" do
    scheduled = create_schedule!(TODAY + 10)
    2.times { edit_schedule scheduled, TODAY - 2, "daily", expected: TODAY + 10 }
    assert_match(/already entered or has changed/, flash[:alert])
    assert_equal 1, rows.count
  end

  test "repeating a past-date edit of a one-time schedule says it was already entered [engineering]" do
    scheduled = create_schedule!(TODAY + 10, TODAY + 10, "never")
    edit_schedule scheduled, TODAY - 2, expected: TODAY + 10
    assert_equal "Scheduled transaction saved.", flash[:notice]
    assert_no_difference [ -> { Transaction.count }, -> { UndoStep.count } ] do
      edit_schedule scheduled, TODAY - 2, "never", expected: TODAY + 10
    end
    assert_redirected_to register_path
    assert_equal ScheduledEntry::ALREADY_GONE, flash[:alert]
    assert_equal 1, rows.count
  end

  test "a deleted repeating schedule and another plan's posted one-time schedule stay a 404 for an edit [engineering]" do
    edit_schedule create_schedule!(TODAY + 10, deleted: true), TODAY - 2
    assert_response :not_found
    other = PlanLifecycle.create_plan(User.create!(email_address: "other-dates@example.com", password: "password123"), name: "Other")
    account = other.accounts.create!(name: "Theirs", type: "checking")
    theirs = other.scheduled_transactions.create!(account: account, date_first: TODAY - 2, date_next: TODAY - 2, frequency: "never", amount: -1_000, deleted: true)
    patch users_budget_account_scheduled_transaction_path(other.public_id, account.public_id, theirs.public_id), params: form(TODAY - 2, "never"), headers: TURBO
    assert_response :not_found
    patch users_budget_account_scheduled_transaction_path(@budget.public_id, @account.public_id, theirs.public_id), params: form(TODAY - 2, "never"), headers: TURBO
    assert_response :not_found
  end

  test "a validation error on an edit keeps what was typed" do
    scheduled = create_schedule!(TODAY + 10)
    edit_schedule scheduled, TODAY - 2, outflow: "abc"
    assert_response :unprocessable_entity
    assert_select "input[name='scheduled_transaction[date]'][value=?]", (TODAY - 2).iso8601
    assert_select "input[name='scheduled_transaction[outflow]'][value=?]", "abc"
    assert_empty rows
  end

  # --- #427: the schedule's day ---

  test "a memo-only edit of a Jan 31 monthly schedule now due Feb 28 keeps both dates, and entering it leads to Mar 31 [engineering]" do
    travel_to Date.new(2027, 2, 10)
    get register_path
    scheduled = create_schedule!(Date.new(2027, 1, 31), Date.new(2027, 2, 28))
    edit_schedule scheduled, Date.new(2027, 2, 28), memo: "new memo"
    assert_redirected_to register_path
    assert_equal "new memo", scheduled.reload.memo
    assert_equal [ Date.new(2027, 1, 31), Date.new(2027, 2, 28) ], dates(scheduled)

    post enter_now_users_budget_account_scheduled_transaction_path(@budget.public_id, @account.public_id, scheduled.public_id), params: { expected_date: "2027-02-28" }, headers: TURBO
    assert_equal Date.new(2027, 3, 31), scheduled.reload.date_next
  end

  test "a memo-only edit of a twice-a-month schedule keeps both of its days [engineering]" do
    scheduled = create_schedule!(Date.new(2026, 1, 31), Date.new(2026, 12, 31), "twiceAMonth")
    edit_schedule scheduled, Date.new(2026, 12, 31), memo: "new memo"
    assert_equal [ Date.new(2026, 1, 31), Date.new(2026, 12, 31) ], dates(scheduled)
  end

  test "a memo-only edit of a schedule that is already due posts nothing and keeps both dates [engineering]" do
    scheduled = create_schedule!(Date.new(2026, 10, 31), TODAY - 15)
    edit_schedule scheduled, TODAY - 15, memo: "new memo"
    assert_redirected_to register_path
    assert_empty rows
    assert_equal [ Date.new(2026, 10, 31), TODAY - 15 ], dates(scheduled)
  end

  test "an untouched date from a form loaded before the schedule moved on is refused [engineering]" do
    scheduled = create_schedule!(TODAY + 5)
    scheduled.update!(date_next: Date.new(2027, 1, 20))
    edit_schedule scheduled, TODAY + 5, expected: TODAY + 5, memo: "new memo"
    assert_match(/already entered or has changed/, flash[:alert])
    assert_equal [ TODAY + 5, Date.new(2027, 1, 20) ], dates(scheduled)
    assert_equal "rent", scheduled.memo
  end

  test "changing the date starts again from the chosen date" do
    scheduled = create_schedule!(Date.new(2026, 1, 31), Date.new(2026, 12, 31))
    edit_schedule scheduled, Date.new(2027, 1, 12)
    assert_equal [ Date.new(2027, 1, 12), Date.new(2027, 1, 12) ], dates(scheduled)
  end

  ENTER = ->(test, scheduled, expected) {
    test.post test.enter_now_users_budget_account_scheduled_transaction_path(test.instance_variable_get(:@budget).public_id, test.instance_variable_get(:@account).public_id, scheduled.public_id), params: { expected_date: expected.iso8601 }, headers: TURBO
  }

  test "changing only the frequency keeps both dates and the Jan 31 anchor: every other month leads to Mar 31 [engineering, #61 D-1]" do
    travel_to Date.new(2027, 2, 10)
    scheduled = create_schedule!(Date.new(2027, 1, 31), Date.new(2027, 2, 28))
    edit_schedule scheduled, Date.new(2027, 2, 28), "everyOtherMonth"
    assert_redirected_to register_path
    assert_equal "everyOtherMonth", scheduled.reload.frequency
    assert_equal [ Date.new(2027, 1, 31), Date.new(2027, 2, 28) ], dates(scheduled)
    ENTER.(self, scheduled, Date.new(2027, 2, 28))
    assert_equal Date.new(2027, 3, 31), scheduled.reload.date_next
    assert_equal 1, rows.size
  end

  test "changing a twice-a-month schedule to monthly keeps the Jan 31 anchor: Feb 16 leads to Feb 28 then Mar 31 [engineering, #61 D-1]" do
    travel_to Date.new(2027, 2, 10)
    scheduled = create_schedule!(Date.new(2027, 1, 31), Date.new(2027, 2, 16), "twiceAMonth")
    edit_schedule scheduled, Date.new(2027, 2, 16), "monthly"
    assert_equal [ Date.new(2027, 1, 31), Date.new(2027, 2, 16) ], dates(scheduled)
    ENTER.(self, scheduled, Date.new(2027, 2, 16))
    assert_equal Date.new(2027, 2, 28), scheduled.reload.date_next
    ENTER.(self, scheduled, Date.new(2027, 2, 28))
    assert_equal Date.new(2027, 3, 31), scheduled.reload.date_next
    assert_equal 2, rows.size
  end

  test "changing the frequency and the date together re-anchors on the chosen date" do
    scheduled = create_schedule!(Date.new(2026, 1, 31), Date.new(2026, 12, 31))
    edit_schedule scheduled, Date.new(2027, 1, 12), "weekly"
    assert_equal [ Date.new(2027, 1, 12), Date.new(2027, 1, 12) ], dates(scheduled)
  end

  test "changing only the frequency on the schedule's own day restarts the cadence from the date shown [reference: enter_now/opt9-opt14]" do
    scheduled = create_schedule!(Date.new(2026, 3, 23), Date.new(2026, 12, 23))
    edit_schedule scheduled, Date.new(2026, 12, 23), "every3Months"
    assert_equal [ Date.new(2026, 12, 23), Date.new(2026, 12, 23) ], dates(scheduled)
  end

  # #61 R4: off-day anchor preservation is for month-based cadences only. A
  # day-based cadence moves the day of the month with no anchor, and "never"
  # has no cadence, so those restart from the date shown, as main did.
  [
    [ "weekly", Date.new(2027, 1, 1), Date.new(2027, 1, 8), "everyOtherWeek", Date.new(2027, 1, 22) ],
    [ "weekly", Date.new(2027, 1, 1), Date.new(2027, 1, 8), "monthly", Date.new(2027, 2, 8) ],
    [ "every4Weeks", Date.new(2027, 1, 1), Date.new(2027, 1, 29), "monthly", Date.new(2027, 2, 28) ],
    [ "everyOtherWeek", Date.new(2027, 1, 5), Date.new(2027, 1, 19), "twiceAMonth", Date.new(2027, 2, 4) ],
    [ "monthly", Date.new(2027, 1, 31), Date.new(2027, 4, 30), "weekly", Date.new(2027, 5, 7) ],
    [ "daily", Date.new(2027, 1, 1), Date.new(2027, 1, 9), "weekly", Date.new(2027, 1, 16) ]
  ].each do |from, first, shown, to, following|
    test "changing only the repeat from #{from} to #{to} on #{shown} restarts from the date shown [engineering, #61 R4]" do
      travel_to Date.new(2027, 1, 1)
      scheduled = create_schedule!(first, shown, from)
      edit_schedule scheduled, shown, to
      assert_equal [ to, shown, shown ], [ scheduled.reload.frequency, *dates(scheduled) ]
      ENTER.(self, scheduled, shown)
      assert_equal following, scheduled.reload.date_next
      assert_equal 1, rows.size
    end
  end

  test "changing a monthly schedule shown on a clamped date to never restarts from the date shown [engineering, #61 R4]" do
    scheduled = create_schedule!(Date.new(2026, 1, 31), Date.new(2026, 2, 28))
    edit_schedule scheduled, Date.new(2026, 2, 28), "never"
    assert_equal [ "never", Date.new(2026, 2, 28), Date.new(2026, 2, 28) ], [ scheduled.reload.frequency, *dates(scheduled) ]
  end

  test "changing a never schedule to monthly restarts from the date shown [engineering, #61 R4]" do
    scheduled = create_schedule!(Date.new(2026, 1, 31), Date.new(2026, 2, 28), "never")
    edit_schedule scheduled, Date.new(2026, 2, 28), "monthly"
    assert_equal [ "monthly", Date.new(2026, 2, 28), Date.new(2026, 2, 28) ], [ scheduled.reload.frequency, *dates(scheduled) ]
  end

  test "a same-frequency edit on an off-day date still keeps both dates for a weekly schedule [engineering, #61 R4]" do
    scheduled = create_schedule!(Date.new(2027, 1, 1), Date.new(2027, 1, 8), "weekly")
    edit_schedule scheduled, Date.new(2027, 1, 8), memo: "new memo"
    assert_equal [ Date.new(2027, 1, 1), Date.new(2027, 1, 8) ], dates(scheduled)
  end

  test "Undo and Redo of a frequency-only edit restore the frequency with both dates [engineering, #61 D-1]" do
    scheduled = create_schedule!(Date.new(2026, 1, 31), Date.new(2026, 2, 28))
    edit_schedule scheduled, Date.new(2026, 2, 28), "everyOtherMonth"
    assert_equal [ "everyOtherMonth", Date.new(2026, 1, 31), Date.new(2026, 2, 28) ], [ scheduled.reload.frequency, *dates(scheduled) ]
    undo
    assert_equal [ "monthly", Date.new(2026, 1, 31), Date.new(2026, 2, 28) ], [ scheduled.reload.frequency, *dates(scheduled) ]
    redo_step
    assert_equal [ "everyOtherMonth", Date.new(2026, 1, 31), Date.new(2026, 2, 28) ], [ scheduled.reload.frequency, *dates(scheduled) ]
    assert_empty rows
  end

  test "Undo and Redo of a frequency-only edit on the schedule's own day restore date_first too" do
    scheduled = create_schedule!(Date.new(2026, 3, 23), Date.new(2026, 12, 23))
    edit_schedule scheduled, Date.new(2026, 12, 23), "weekly"
    undo
    assert_equal [ "monthly", Date.new(2026, 3, 23), Date.new(2026, 12, 23) ], [ scheduled.reload.frequency, *dates(scheduled) ]
    redo_step
    assert_equal [ "weekly", Date.new(2026, 12, 23), Date.new(2026, 12, 23) ], [ scheduled.reload.frequency, *dates(scheduled) ]
  end

  test "a frequency-only edit of an overdue schedule posts nothing and keeps both dates; the job posts it once [engineering, #61 D-1]" do
    scheduled = create_schedule!(Date.new(2026, 10, 31), TODAY - 15)
    edit_schedule scheduled, TODAY - 15, "everyOtherMonth"
    assert_redirected_to register_path
    assert_empty rows
    assert_equal [ "everyOtherMonth", Date.new(2026, 10, 31), TODAY - 15 ], [ scheduled.reload.frequency, *dates(scheduled) ]
    2.times { ScheduledPosting.run! }
    assert_equal [ TODAY - 15 ], rows.pluck(:date)
  end

  test "the same frequency-only edit sent twice changes and posts nothing more [engineering, #61 D-1]" do
    scheduled = create_schedule!(Date.new(2026, 10, 31), TODAY - 15)
    2.times { edit_schedule scheduled, TODAY - 15, "everyOtherMonth", expected: TODAY - 15 }
    assert_equal [ "everyOtherMonth", Date.new(2026, 10, 31), TODAY - 15 ], [ scheduled.reload.frequency, *dates(scheduled) ]
    assert_empty rows
  end

  test "a frequency-only edit from a form loaded before the schedule moved on is refused [engineering, #61 D-1]" do
    scheduled = create_schedule!(TODAY + 5)
    scheduled.update!(date_next: Date.new(2027, 1, 20))
    edit_schedule scheduled, TODAY + 5, "weekly", expected: TODAY + 5
    assert_match(/already entered or has changed/, flash[:alert])
    assert_equal [ "monthly", TODAY + 5, Date.new(2027, 1, 20) ], [ scheduled.reload.frequency, *dates(scheduled) ]
  end

  test "Undo and Redo of a memo-only edit and of a date edit restore both dates" do
    scheduled = create_schedule!(Date.new(2026, 1, 31), Date.new(2026, 12, 31))
    edit_schedule scheduled, Date.new(2026, 12, 31), memo: "new memo"
    edit_schedule scheduled, Date.new(2027, 1, 12), memo: "new memo"
    undo
    assert_equal [ Date.new(2026, 1, 31), Date.new(2026, 12, 31) ], dates(scheduled)
    undo
    assert_equal [ Date.new(2026, 1, 31), Date.new(2026, 12, 31) ], dates(scheduled)
    assert_equal "rent", scheduled.memo
    redo_step
    assert_equal "new memo", scheduled.reload.memo
    assert_equal [ Date.new(2026, 1, 31), Date.new(2026, 12, 31) ], dates(scheduled)
    redo_step
    assert_equal [ Date.new(2027, 1, 12), Date.new(2027, 1, 12) ], dates(scheduled)
  end

  # --- Enter Now ---

  { "future" => TODAY + 5, "due" => TODAY, "overdue" => TODAY - 40 }.each do |label, date|
    test "Enter Now on a #{label} schedule posts an approved row [reference: scheduled/enter_now/ accepted: true]" do
      savings = @budget.accounts.create!(name: "Savings", type: "savings")
      scheduled = create_schedule!(date, date, payee: savings.transfer_payee, transfer_account: savings, category: nil)
      post enter_now_users_budget_account_scheduled_transaction_path(@budget.public_id, @account.public_id, scheduled.public_id), params: { expected_date: date.iso8601 }, headers: TURBO
      assert_equal [ true, true ], rows.pluck(:approved)
      undo
      assert_empty rows
      redo_step
      assert_equal [ true, true ], rows.pluck(:approved)
    end
  end

  test "undoing Enter Now on an overdue schedule makes it due again, so the next run posts it" do
    scheduled = create_schedule!(TODAY - 3)
    post enter_now_users_budget_account_scheduled_transaction_path(@budget.public_id, @account.public_id, scheduled.public_id), params: { expected_date: (TODAY - 3).iso8601 }, headers: TURBO
    undo
    ScheduledPosting.run!(on: TODAY)
    assert_equal [ [ TODAY - 3, false ] ], rows.pluck(:date, :approved)
  end

  %i[account transfer_account].each do |which|
    test "Enter Now is hidden and refused when the #{which.to_s.humanize(capitalize: false)} is closed [engineering]" do
      savings = @budget.accounts.create!(name: "Savings", type: "savings")
      scheduled = create_schedule!(TODAY + 5, payee: savings.transfer_payee, transfer_account: savings, category: nil)
      (which == :account ? @account : savings).update!(closed: true)
      path = enter_now_users_budget_account_scheduled_transaction_path(@budget.public_id, @account.public_id, scheduled.public_id)

      get register_path
      assert_select "tr.data-table__row--scheduled", count: 1
      assert_select "form[action=?]", path, count: 0

      assert_no_difference [ -> { Transaction.count }, -> { UndoStep.count } ] do
        post path, params: { expected_date: (TODAY + 5).iso8601 }, headers: TURBO
      end
      assert_match(/is closed, so it cannot be entered/, flash[:alert])
      assert_equal [ TODAY + 5, TODAY + 5 ], dates(scheduled)
    end
  end
end
