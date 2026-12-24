require "test_helper"

# Split scheduled transactions (#407). [reference] values are those of
# fixtures/undocumented/scheduled/create/scheduled_split.json and
# enter_now/scheduled_split.json; the rest is [engineering]. Synthetic data.
class ScheduledSplitTest < ActionDispatch::IntegrationTest
  TURBO = { "X-Turbo-Request-Id" => "t1" }.freeze
  TODAY = Date.new(2026, 12, 15)
  JAN = Date.new(2027, 1, 1)
  FEB = Date.new(2027, 2, 1)

  setup do
    travel_to TODAY
    @user = User.create!(email_address: "scheduled-split@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Split schedule plan")
    @account = @budget.accounts.create!(name: "Checking", type: "checking")
    @savings = @budget.accounts.create!(name: "Savings", type: "savings")
    group = @budget.category_groups.create!(name: "Everyday")
    @groceries = group.categories.create!(budget: @budget, name: "Groceries")
    @vacation = group.categories.create!(budget: @budget, name: "Vacation")
    @payee = @budget.payees.create!(name: "Market")
    @sched = @budget.scheduled_transactions.create!(account: @account, date_first: JAN, date_next: JAN, frequency: "monthly",
      amount: -30_000, payee: @payee, memo: "sched split", category: @groceries)
  end

  def path_args(account = @account) = [ @budget.public_id, account.public_id, @sched.public_id ]
  def register_path = users_budget_account_transactions_path(@budget.public_id, @account.public_id)
  def split_path = users_budget_account_scheduled_transaction_split_path(*path_args)
  def edit_split_path = edit_users_budget_account_scheduled_transaction_split_path(*path_args)
  def sched_path = users_budget_account_scheduled_transaction_path(*path_args)
  def edit_path = edit_users_budget_account_scheduled_transaction_path(*path_args)
  def enter_path = enter_now_users_budget_account_scheduled_transaction_path(*path_args)

  def row(amount, category: nil, payee: "", memo: "")
    { payee: payee, category_id: category&.public_id.to_s, memo: memo,
      outflow: amount.negative? ? format("%.2f", -amount / 1000.0) : "", inflow: amount.positive? ? format("%.2f", amount / 1000.0) : "" }
  end

  def split!(*rows, total: -30_000, action: "save")
    rows = [ row(-20_000, category: @groceries), row(-10_000, category: @vacation) ] if rows.empty?
    patch split_path, params: { split_action: action, split: {
      outflow: total.negative? ? format("%.2f", -total / 1000.0) : "", inflow: total.positive? ? format("%.2f", total / 1000.0) : "",
      rows: rows.each_with_index.to_h { |r, i| [ i.to_s, r ] }
    } }, headers: TURBO
  end

  def enter!(expected = @sched.reload.date_next)
    post enter_path, params: { expected_date: expected.iso8601 }, headers: TURBO
  end

  def undo!(direction = "undo")
    post "/users/budgets/#{@budget.public_id}/#{direction}", headers: TURBO
  end

  def history_step(direction, step: UndoStep.last)
    step_history = UndoHistory.new(user: @user, budget: @budget, session_key: step.session_key, token: step.token)
    UndoStep.transaction { step_history.public_send("#{direction}!") }
  end

  def rows = @budget.transactions.not_deleted
  def balance(account = @account) = account.reload.balance
  def activity(category, date = TODAY) = category.month_categories.find_by(month: date.beginning_of_month)&.activity.to_i

  def schedule_state
    [ @budget.reload.server_knowledge, @budget.scheduled_transactions.order(:id).map(&:attributes),
      ScheduledSubTransaction.order(:id).map(&:attributes), @budget.payees.order(:id).map(&:attributes),
      rows.count, @budget.accounts.order(:id).pluck(:balance), UndoStep.order(:id).pluck(:id, :undone) ]
  end

  def assert_name_refused
    before = schedule_state
    2.times do
      yield
      assert_response :unprocessable_entity
      assert_select "[role=alert]", text: /To\/From/
      assert_no_match(/payee_id|transfer_account_id/, response.body)
      assert_equal before, schedule_state
    end
  end

  test "a raw transfer name cannot create a future or immediately posted schedule, or change an ordinary payee" do
    [ "Transfer : Savings", "transfer : SAVINGS" ].each do |name|
      [ JAN, TODAY ].each do |date|
        fields = { date: date.iso8601, frequency: "monthly", payee: name, outflow: "30", memo: "changed" }
        assert_name_refused do
          post users_budget_account_scheduled_transactions_path(*path_args.first(2)), params: { scheduled_transaction: fields }, headers: TURBO
        end
        assert_name_refused do
          patch sched_path, params: { expected_date: JAN.iso8601, scheduled_transaction: fields }, headers: TURBO
        end
      end
    end
  end

  test "own transfer name keeps both links but another account name cannot redirect or unlink" do
    @budget.accounts.create!(name: "Reserve", type: "checking")
    edit!(payee: "To/From Savings", category: nil)
    submit_form!("false", payee: "transfer : SAVINGS", outflow: "30")
    assert_redirected_to register_path
    assert_equal [ @savings.id, @savings.transfer_payee.id, "from the form" ],
      [ @sched.reload.transfer_account_id, @sched.payee_id, @sched.memo ]
    assert_name_refused { submit_form!("false", payee: "Transfer : Reserve", outflow: "40") }
    submit_form!("false", payee: "Market", outflow: "30")
    assert_redirected_to register_path
    assert_nil @sched.reload.transfer_account_id
    assert_equal @payee, @sched.payee
  end

  test "raw names on split parents and rows leave all lines intact and enter only the intended transfer once" do
    split!(row(-20_000, category: @groceries), row(-10_000, payee: "To/From Savings"))
    assert_redirected_to register_path
    assert_name_refused { submit_form!("true", payee: "transfer : SAVINGS") }
    assert_name_refused { split!(row(-20_000, payee: "New", category: @groceries), row(-10_000, payee: "TRANSFER : savings")) }
    assert_enters
    assert_equal [ -30_000, 10_000, 2, FEB ], [ balance, balance(@savings), rows.count, @sched.reload.date_next ]
    before = schedule_state
    enter!(JAN)
    assert_equal before, schedule_state
  end

  test "legacy split parent and line can be corrected without posting" do
    split!
    @sched.update!(payee: @savings.transfer_payee)
    assert_name_refused { submit_form!("true", payee: "Transfer : Savings") }
    before = schedule_state
    split!
    assert_response :unprocessable_entity
    assert_equal before, schedule_state
    submit_form!("true", payee: "Market")
    assert_redirected_to register_path
    @sched.reload.lines.last.update!(payee: @savings.transfer_payee)
    assert_name_refused { split!(row(-20_000, category: @groceries), row(-10_000, payee: "Transfer : Savings")) }
    split!(row(-20_000, category: @groceries), row(-10_000, payee: "To/From Savings"))
    assert_redirected_to register_path
    assert_equal @savings, @sched.reload.lines.last.transfer_account
    assert_equal [ 0, 0, 0 ], [ balance, balance(@savings), rows.count ]
  end

  test "legacy unlinked payee requires an explicit correction and the due job posts it once" do
    @sched.update!(payee: @savings.transfer_payee, category: nil)
    assert_name_refused { submit_form!("false", payee: "Transfer : Savings", outflow: "30") }
    edit!(payee: "To/From Savings", category: nil)
    assert_equal @savings, @sched.reload.transfer_account
    @sched.update!(date_first: TODAY, date_next: TODAY)
    ScheduledPosting.run!
    assert_equal [ -30_000, 30_000, 2, TODAY.next_month ], [ balance, balance(@savings), rows.count, @sched.reload.date_next ]
    before = schedule_state
    ScheduledPosting.run!
    assert_equal before, schedule_state
  end

  def lines = @sched.reload.lines.map { |line| [ line.amount, line.category&.name, line.memo ] }

  test "create: the split editor saves 20.00 Groceries and 10.00 Vacation on the schedule and posts nothing [reference]" do
    get edit_path
    assert_select "a[href=?]", edit_split_path, text: "Split this scheduled transaction"
    get edit_split_path
    assert_response :success
    assert_select "input#split_outflow[value='30.00']"
    assert_select "button", text: "Auto-Distribute", count: 0

    split!
    assert_redirected_to register_path
    @sched.reload
    assert_equal [ -30_000, nil, JAN, "monthly" ], [ @sched.amount, @sched.category_id, @sched.date_next, @sched.frequency ]
    assert_equal [ [ -20_000, "Groceries", "" ], [ -10_000, "Vacation", "" ] ], lines
    assert_empty rows
    assert_equal 0, balance

    get register_path, headers: TURBO
    assert_select "tr.data-table__row--scheduled td[data-label=Category]", text: "Split"
    assert_select "form[action=?]", enter_path
  end

  test "Enter Now on Dec 15 posts one 30.00 split dated Dec 15 and moves the schedule to Feb 1 [reference]" do
    split!
    line_ids = @sched.lines.map(&:id)
    enter!
    assert_redirected_to register_path

    posted = rows.sole
    assert_equal [ TODAY, -30_000, "uncleared", true, nil, @payee.id, "sched split", @account.id ],
      [ posted.date, posted.amount, posted.cleared, posted.approved, posted.category_id, posted.payee_id, posted.memo, posted.account_id ]
    assert_equal [ [ -20_000, @groceries.id ], [ -10_000, @vacation.id ] ], posted.sub_transactions.order(:id).pluck(:amount, :category_id)
    assert_equal(-30_000, balance)
    assert_equal [ -20_000, -10_000 ], [ activity(@groceries), activity(@vacation) ]
    assert_equal FEB, @sched.reload.date_next
    assert_equal line_ids, @sched.lines.map(&:id)
  end

  test "the flag, and each line's memo and payee, are carried in stored order" do
    split!(row(-10_000, category: @vacation, memo: "trip", payee: "Airline"), row(-20_000, category: @groceries, memo: "food"))
    @sched.update!(flag_color: "blue")
    enter!
    posted = rows.sole
    assert_equal "blue", posted.flag_color
    assert_equal [ [ "trip", "Airline" ], [ "food", nil ] ], posted.sub_transactions.order(:id).map { |sub| [ sub.memo, sub.payee&.name ] }
  end

  test "a transfer line posts its counterpart in the other account; Undo and Redo move both" do
    split!(row(-20_000, category: @groceries), row(-10_000, payee: "To/From Savings"))
    assert_redirected_to register_path
    enter!
    posted = rows.where(account_id: @account.id).sole
    line = posted.sub_transactions.where(transfer_account_id: @savings.id).sole
    pair = rows.where(account_id: @savings.id).sole
    assert_equal [ pair.id, 10_000 ], [ line.transfer_transaction_id, pair.amount ]
    assert_equal [ -30_000, 10_000, -20_000 ], [ balance, balance(@savings), activity(@groceries) ]

    history_step(:undo)
    assert_empty rows
    assert_equal [ 0, 0, 0, JAN ], [ balance, balance(@savings), activity(@groceries), @sched.reload.date_next ]
    history_step(:redo)
    assert_equal [ posted.id, pair.id ].sort, rows.ids.sort
    assert_equal [ -30_000, 10_000, -20_000, FEB ], [ balance, balance(@savings), activity(@groceries), @sched.reload.date_next ]
  end

  test "mixed signs" do
    split!(row(-40_000, category: @groceries), row(10_000, category: @vacation))
    enter!
    assert_equal [ -30_000, -40_000, 10_000 ], [ balance, activity(@groceries), activity(@vacation) ]
  end

  test "a card account posts the lines as card spending" do
    card = @budget.accounts.create!(name: "Card", type: "creditCard")
    @sched.update!(account: card)
    patch users_budget_account_scheduled_transaction_split_path(*path_args(card)), params: { split_action: "save", split: {
      outflow: "30.00", rows: { "0" => row(-20_000, category: @groceries), "1" => row(-10_000, category: @vacation) } } }, headers: TURBO
    post enter_now_users_budget_account_scheduled_transaction_path(*path_args(card)), params: { expected_date: JAN.iso8601 }, headers: TURBO
    posted = rows.sole
    assert_equal [ card.id, -30_000, "uncleared", 2 ], [ posted.account_id, posted.amount, posted.cleared, posted.sub_transactions.count ]
    assert_equal(-30_000, balance(card))
    assert_equal(-20_000, @groceries.month_categories.find_by!(month: TODAY.beginning_of_month).credit_activity)
  end

  test "a never split posts once and leaves the list with its lines untouched; Undo restores it" do
    split!
    @sched.update!(frequency: "never")
    line_ids = @sched.lines.map(&:id)
    enter!
    assert @sched.reload.deleted
    assert_equal line_ids, @sched.lines.map(&:id)
    history_step(:undo)
    assert_not @sched.reload.deleted
    assert_empty rows
  end

  [ 0, 3 ].each do |days|
    test "the hourly job posts a split that is #{days.zero? ? "due today" : "overdue"}, once only" do
      split!
      due = TODAY - days
      @sched.update!(date_first: due, date_next: due)
      2.times { ScheduledPosting.run! }

      posted = rows.sole
      assert_equal [ due, -30_000, false, 2 ], [ posted.date, posted.amount, posted.approved, posted.sub_transactions.count ]
      assert_equal(-30_000, balance)
      assert_equal due.advance(months: 1), @sched.reload.date_next
    end
  end

  test "saving a split schedule with a past date posts the split at once; Undo removes it" do
    split!
    patch sched_path, params: { expected_date: JAN.iso8601, scheduled_transaction: { date: "2026-12-10", frequency: "monthly", payee: "Market", memo: "sched split" } }, headers: TURBO
    assert_redirected_to register_path
    posted = rows.sole
    assert_equal [ Date.new(2026, 12, 10), -30_000, 2 ], [ posted.date, posted.amount, posted.sub_transactions.count ]
    assert_equal Date.new(2027, 1, 10), @sched.reload.date_next

    history_step(:undo)
    assert_empty rows
    assert_equal [ JAN, 0 ], [ @sched.reload.date_next, balance ]
  end

  test "a double Enter Now posts one split" do
    split!
    enter!(JAN)
    enter!(JAN)
    assert_equal 1, rows.count
    assert_equal(-30_000, balance)
  end

  test "lines that do not add up: the editor shows the mismatch and saves nothing" do
    split!(row(-20_000, category: @groceries), row(-5_000, category: @vacation))
    assert_response :unprocessable_entity
    assert_select "p", text: "The split rows do not add up to the total."
    assert_select "button", text: "Update Total"
    assert_select "button", text: "Adjust Manually"
    assert_not @sched.reload.split?

    split!(row(-20_000, category: @groceries), row(-5_000, category: @vacation), action: "update_total")
    assert_select "input#split_outflow[value='25.00']"
    split!(row(-20_000, category: @groceries), row(-5_000, category: @vacation), action: "add_row")
    assert_select "fieldset.split-editor__row", count: 3
    assert_not @sched.reload.split?
  end

  test "lines that do not add up are refused by Enter Now, a due save and the job" do
    split!
    @sched.lines.first.update!(amount: -1_000)
    enter!
    assert_redirected_to register_path
    assert_equal "The split lines of that schedule do not add up to its total, so it cannot be entered.", flash[:alert]

    patch sched_path, params: { expected_date: JAN.iso8601, scheduled_transaction: { date: "2026-12-10", frequency: "monthly", payee: "Market" } }, headers: TURBO
    assert_response :unprocessable_entity
    assert_select "p", text: ScheduledEntry::LINES_MISMATCH

    @sched.update!(date_first: TODAY, date_next: TODAY)
    ScheduledPosting.run!
    assert_empty rows
    assert_equal TODAY, @sched.reload.date_next
  end

  test "the split editor's errors, the row limit and the Inflow rule are the transaction editor's" do
    split!(row(-30_000).merge(category_id: "nope"))
    assert_response :unprocessable_entity
    assert_select "p.field__error", text: "Choose a category from the list."
    split!(row(-30_000, payee: "To/From Nowhere"))
    assert_select "p.field__error", text: "There is no other open account with that name. Choose a To/From entry from the list."

    card = @budget.accounts.create!(name: "Card", type: "creditCard")
    @sched.update!(account: card)
    inflow = @budget.categories.not_deleted.where(internal: true).find { |c| c.name == "Inflow: Ready to Assign" }
    patch users_budget_account_scheduled_transaction_split_path(*path_args(card)), params: { split_action: "save", split: {
      outflow: "30.00", rows: { "0" => row(-30_000).merge(category_id: inflow.public_id) } } }, headers: TURBO
    assert_response :unprocessable_entity
    assert_select "p.field__error", text: "Choose a category from the list."
    assert_not @sched.reload.split?

    get edit_users_budget_account_scheduled_transaction_split_path(*path_args(card))
    assert_select "select option", text: "Inflow: Ready to Assign", count: 0
  end

  test "a scheduled transfer cannot be split" do
    @sched.update!(category: nil, payee: @savings.transfer_payee, transfer_account: @savings)
    get edit_split_path
    assert_redirected_to register_path
    assert_match "A scheduled transfer cannot be split here.", flash[:alert]
    split!
    assert_redirected_to register_path
    assert_not @sched.reload.split?
  end

  test "another user's schedule, another account's and a deleted one are a 404" do
    get edit_users_budget_account_scheduled_transaction_split_path(*path_args(@savings))
    assert_response :not_found

    other = User.create!(email_address: "scheduled-split-other@example.com", password: "password123")
    plan = PlanLifecycle.create_plan(other, name: "Other plan")
    account = plan.accounts.create!(name: "Checking", type: "checking")
    theirs = plan.scheduled_transactions.create!(account: account, date_first: JAN, date_next: JAN, frequency: "monthly", amount: -1_000)
    args = [ plan.public_id, account.public_id, theirs.public_id ]
    get edit_users_budget_account_scheduled_transaction_split_path(*args)
    assert_response :not_found
    patch users_budget_account_scheduled_transaction_split_path(*args), params: { split: { outflow: "1.00", rows: { "0" => row(-1_000) } } }, headers: TURBO
    assert_response :not_found
    assert_not theirs.reload.split?

    @sched.update!(deleted: true)
    split!
    assert_response :not_found
  end

  test "the schedule editor of a split edits date, frequency, payee and memo and sends no amount or category" do
    split!
    get edit_path
    assert_response :success
    assert_select "input[name='scheduled_transaction[outflow]']", count: 0
    assert_select "input[name='scheduled_transaction[inflow]']", count: 0
    assert_select "select[name='scheduled_transaction[category_id]']", count: 0
    assert_select "p", text: "-$30.00"
    assert_select "a[href=?]", edit_split_path, text: "Edit the split rows"

    patch sched_path, params: { expected_date: JAN.iso8601, scheduled_transaction: { date: "2027-01-05", frequency: "weekly", payee: "Grocer", memo: "changed" } }, headers: TURBO
    assert_redirected_to register_path
    @sched.reload
    assert_equal [ Date.new(2027, 1, 5), "weekly", "Grocer", "changed", -30_000, nil ],
      [ @sched.date_next, @sched.frequency, @sched.payee.name, @sched.memo, @sched.amount, @sched.category_id ]
    assert_equal [ [ -20_000, "Groceries", "" ], [ -10_000, "Vacation", "" ] ], lines
  end

  [ { outflow: "99.00" }, { inflow: "99.00" }, { category: true } ].each do |typed|
    test "a form loaded before another tab split the schedule is refused with #{typed.keys.first}" do
      get edit_path
      assert_select "input[name='scheduled_transaction[outflow]']"
      split!
      before = [ @sched.reload.attributes, lines, UndoStep.count, @budget.payees.count ]

      sent = typed[:category] ? { category_id: @vacation.public_id } : typed
      patch sched_path, params: { expected_date: JAN.iso8601, scheduled_transaction: { date: "2027-01-05", frequency: "weekly", payee: "Grocer", memo: "stale", **sent } }, headers: TURBO
      assert_redirected_to register_path
      assert_equal "That scheduled transaction was already entered or has changed. Reload the register to see its next date.", flash[:alert]
      assert_equal before, [ @sched.reload.attributes, lines, UndoStep.count, @budget.payees.count ]
    end
  end

  def submit_form!(shown, fields)
    patch sched_path, params: { expected_date: JAN.iso8601, shown_split: shown, scheduled_transaction: { date: "2027-01-05", frequency: "weekly", payee: "Grocer", memo: "from the form", **fields } }.compact, headers: TURBO
  end

  def assert_stale_form
    before = [ @sched.reload.attributes, lines, UndoStep.count, @budget.payees.count, rows.count ]
    yield
    assert_redirected_to register_path
    assert_equal Users::ScheduledTransactionsController::STALE_FORM, flash[:alert]
    assert_equal before, [ @sched.reload.attributes, lines, UndoStep.count, @budget.payees.count, rows.count ]
  end

  test "two tabs: a form that showed the ordinary schedule is refused after the other tab split it" do
    get edit_path
    assert_select "input[type=hidden][name=shown_split][value=false]"
    split!
    assert_stale_form { submit_form!("false", { outflow: "", inflow: "" }) }
  end

  test "two tabs: a form that showed the split is refused after the other tab undid the split" do
    split!
    get edit_path, headers: TURBO
    assert_select "input[type=hidden][name=shown_split][value=true]"
    history_step(:undo)
    assert_not @sched.reload.split?
    assert_stale_form { submit_form!("true", {}) }
    assert_equal [ -30_000, @groceries.id ], [ @sched.amount, @sched.category_id ]
  end

  test "an ordinary schedule's update with neither an outflow nor an inflow key is refused; emptying both fields saves" do
    assert_stale_form { submit_form!(nil, {}) }
    assert_stale_form { submit_form!(nil, { category_id: @vacation.public_id }) }

    submit_form!("false", { outflow: "", inflow: "" })
    assert_equal "Scheduled transaction saved.", flash[:notice]
    assert_equal 0, @sched.reload.amount
  end

  { "without shown_split" => nil, "with a forged shown_split" => "true" }.each do |name, shown|
    %i[outflow inflow category_id].each do |key|
      test "an ordinary form #{name} and a blank #{key} is refused on a split schedule" do
        split!
        assert_stale_form { submit_form!(shown, { key => "" }) }
      end
    end

    test "a split's own form #{name} and no amount or category keys is saved" do
      split!
      submit_form!(shown, {})
      assert_equal "Scheduled transaction saved.", flash[:notice]
      assert_equal "from the form", @sched.reload.memo
    end
  end

  test "a crafted split row that is not a hash is read as an empty row" do
    patch split_path, params: { split_action: "save", split: { outflow: "30.00", rows: { "0" => "x", "1" => row(-20_000, category: @groceries), "2" => row(-10_000, category: @vacation) } } }, headers: TURBO
    assert_redirected_to register_path
    assert_equal [ [ -20_000, "Groceries", "" ], [ -10_000, "Vacation", "" ] ], lines
  end

  test "a payee that would make a split schedule a transfer is refused" do
    split!
    [ "To/From Savings", "To/From Nowhere" ].each do |payee|
      patch sched_path, params: { expected_date: JAN.iso8601, scheduled_transaction: { date: JAN.iso8601, frequency: "monthly", payee: payee } }, headers: TURBO
      assert_response :unprocessable_entity
      assert_select "p", text: Users::ScheduledTransactionsController::SPLIT_TRANSFER
      assert_nil @sched.reload.transfer_account_id
    end
  end

  test "saving lines is soft and advances knowledge, so a delta request returns the schedule" do
    split!
    old = @sched.lines.map(&:id)
    knowledge = @budget.reload.server_knowledge
    split!(row(-25_000, category: @groceries), row(-5_000, category: @vacation))
    assert_redirected_to register_path
    assert_equal [ true, true ], ScheduledSubTransaction.where(id: old).pluck(:deleted)
    assert_operator @sched.reload.knowledge, :>, knowledge
    assert_includes @budget.scheduled_transactions.where(knowledge: knowledge + 1..).ids, @sched.id
  end

  test "deleting a split schedule leaves its lines; Undo restores it" do
    split!
    ids = @sched.lines.map(&:id)
    delete sched_path, headers: TURBO
    assert @sched.reload.deleted
    assert_equal ids, @sched.lines.map(&:id)
    history_step(:undo)
    assert_not @sched.reload.deleted
  end

  test "Undo and Redo of saving lines: first split, then a line edit" do
    split!
    first = @sched.lines.map(&:id)
    split!(row(-25_000, category: @groceries, memo: "more"), row(-10_000, category: @vacation), total: -35_000)
    second = @sched.lines.map(&:id)

    history_step(:undo)
    assert_equal [ first, -30_000 ], [ @sched.reload.lines.map(&:id), @sched.amount ]
    history_step(:undo)
    assert_equal [ false, -30_000, @groceries.id ], [ @sched.reload.split?, @sched.amount, @sched.category_id ]
    history_step(:redo)
    assert_equal [ first, nil ], [ @sched.reload.lines.map(&:id), @sched.category_id ]
    history_step(:redo)
    assert_equal [ second, -35_000 ], [ @sched.reload.lines.map(&:id), @sched.amount ]
    assert_equal [ [ -25_000, "Groceries", "more" ], [ -10_000, "Vacation", "" ] ], lines
  end

  test "Undo and Redo of Enter Now remove and bring back the same row and lines" do
    split!
    enter!
    posted = rows.sole
    sub_ids = posted.sub_transactions.order(:id).ids
    history_step(:undo)
    assert_empty rows
    assert_empty SubTransaction.where(id: sub_ids)
    assert_equal [ JAN, 0, 0, 0 ], [ @sched.reload.date_next, balance, activity(@groceries), activity(@vacation) ]
    history_step(:redo)
    assert_equal posted.id, rows.sole.id
    assert_equal sub_ids, posted.reload.sub_transactions.order(:id).ids
    assert_equal [ FEB, -30_000, -20_000, -10_000 ], [ @sched.reload.date_next, balance, activity(@groceries), activity(@vacation) ]
  end

  test "changing the lines after Enter Now makes the older Undo step refuse" do
    split!
    enter!
    step = UndoStep.order(:position).last
    # Another tab: same total, different lines.
    @sched.lines.each { |line| line.update!(deleted: true) }
    @sched.scheduled_sub_transactions.create!(amount: -30_000, category: @vacation)
    error = assert_raises(UndoHistory::Refused) { history_step(:undo) }
    assert_equal UndoHistory::STALE, error.message
    assert_not step.reload.undone
    assert_equal [ 1, FEB ], [ rows.count, @sched.reload.date_next ]
  end

  test "splitting a schedule after another step on it makes that older step refuse" do
    patch sched_path, params: { expected_date: JAN.iso8601, scheduled_transaction: { date: JAN.iso8601, frequency: "monthly", payee: "Market", memo: "edited", outflow: "30.00" } }, headers: TURBO
    step = UndoStep.order(:position).last
    @sched.reload.scheduled_sub_transactions.create!(amount: -30_000, category: @vacation)
    assert_raises(UndoHistory::Refused) { history_step(:undo) }
    assert_not step.reload.undone
  end

  test "an Undo step recorded before lines were snapshotted still applies" do
    history = UndoHistory.new(user: @user, budget: @budget, session_key: "old", token: "old")
    before = @sched.attributes.slice(*UndoSnapshot::SCHED_FIELDS).as_json
    @sched.update!(memo: "newer")
    after = @sched.attributes.slice(*UndoSnapshot::SCHED_FIELDS).as_json
    history.record!(kind: :edit_scheduled, before: { "tx" => {}, "sub" => {}, "sched" => { @sched.id.to_s => before } },
      after: { "tx" => {}, "sub" => {}, "sched" => { @sched.id.to_s => after } })
    history.undo!
    assert_equal "sched split", @sched.reload.memo
    history.redo!
    assert_equal "newer", @sched.reload.memo
  end

  test "an old Undo step that would give a split schedule another amount refuses" do
    history = UndoHistory.new(user: @user, budget: @budget, session_key: "old", token: "old")
    after = @sched.attributes.slice(*UndoSnapshot::SCHED_FIELDS).as_json.merge("category_id" => nil)
    @sched.update!(category: nil)
    history.record!(kind: :edit_scheduled, before: { "tx" => {}, "sub" => {}, "sched" => { @sched.id.to_s => after.merge("amount" => -12_000) } },
      after: { "tx" => {}, "sub" => {}, "sched" => { @sched.id.to_s => after } })
    @sched.scheduled_sub_transactions.create!(amount: -30_000, category: @vacation)
    assert_raises(UndoHistory::Refused) { history.undo! }
    assert_equal(-30_000, @sched.reload.amount)
  end

  # A step recorded before lines were snapshotted: no `schedlines` key.
  def old_step!(kind)
    split!(row(-10_000, category: @groceries), row(-10_000, category: @vacation, payee: "Airline"), row(-10_000, payee: "To/From Savings"))
    assert_equal 3, @sched.reload.lines.size
    UndoStep.delete_all
    live = @sched.attributes.slice(*UndoSnapshot::SCHED_FIELDS).as_json
    gone = live.merge("deleted" => true)
    before, after = kind == :create_scheduled ? [ gone, live ] : [ live, gone ]
    image = ->(attrs) { { "tx" => {}, "sub" => {}, "sched" => { @sched.id.to_s => attrs } } }
    UndoHistory.new(user: @user, budget: @budget, session_key: "old", token: "old").record!(kind: kind, before: image.(before), after: image.(after))
    if kind == :create_scheduled
      history_step(:undo)
    else
      @sched.update!(deleted: true)
    end
    assert @sched.reload.deleted
  end

  { create_scheduled: [ "Redo of an old create", :redo ], delete_scheduled: [ "Undo of an old delete", :undo ] }.each do |kind, (name, direction)|
    {
      "transfer account" => -> { @savings.update!(deleted: true) },
      "category" => -> { @vacation.update!(deleted: true) },
      "payee" => -> { @budget.payees.find_by!(name: "Airline").update!(deleted: true) }
    }.each do |reference, remove|
      test "#{name} is refused after a line's #{reference} was deleted" do
        old_step!(kind)
        instance_exec(&remove)
        assert_refused(direction)
        assert @sched.reload.deleted
      end
    end

    test "#{name} of a split schedule with intact lines still works" do
      old_step!(kind)
      history_step(direction)
      assert_not @sched.reload.deleted
      assert_equal 3, @sched.lines.size
    end
  end

  def assert_refused(direction = :undo, step: UndoStep.last)
    before = [ @sched.reload.attributes, lines, rows.count, UndoStep.order(:id).pluck(:id, :undone) ]
    error = assert_raises(UndoHistory::Refused) { history_step(direction, step: step) }
    assert_equal UndoHistory::STALE, error.message
    assert_equal before, [ @sched.reload.attributes, lines, rows.count, UndoStep.order(:id).pluck(:id, :undone) ]
  end

  def edit!(payee: "Market", category: @groceries)
    patch sched_path, params: { expected_date: JAN.iso8601, scheduled_transaction: { date: JAN.iso8601, frequency: "monthly", payee: payee, category_id: category&.public_id.to_s, memo: "sched split", outflow: "30.00" } }, headers: TURBO
    assert_redirected_to register_path
  end

  def assert_enters
    enter!
    assert_equal "Entered the scheduled transaction.", flash[:notice]
  end

  test "Undo of a split is refused after the schedule's own category was deleted" do
    gamma = @groceries.category_group.categories.create!(budget: @budget, name: "Gamma")
    @sched.update!(category: gamma)
    split!
    split_step = UndoStep.sole
    other = open_session
    other.sign_in_as(@user)
    other.delete users_budget_category_path(@budget.public_id, gamma.public_id), params: { impact_digest: CategoryRemoval.digest([ gamma ]) }, headers: TURBO
    assert gamma.reload.deleted
    assert_not_equal split_step.session_key, UndoStep.last.session_key

    assert_refused(step: split_step)
    assert gamma.reload.deleted
    assert @sched.reload.split?
    assert_nil @sched.category_id
    assert_enters
  end

  test "same-session Undo restores the category before reversing the scheduled split" do
    gamma = @groceries.category_group.categories.create!(budget: @budget, name: "Gamma")
    @sched.update!(category: gamma)
    split!
    original_lines = lines
    delete users_budget_category_path(@budget.public_id, gamma.public_id), params: { impact_digest: CategoryRemoval.digest([ gamma ]) }, headers: TURBO
    assert gamma.reload.deleted
    assert_equal %w[split_scheduled delete_category], UndoStep.order(:position).pluck(:kind)

    undo!
    assert_not gamma.reload.deleted
    assert_equal original_lines, lines
    assert @sched.reload.split?
    assert_nil @sched.category_id

    undo!
    assert_not @sched.reload.split?
    assert_equal gamma.id, @sched.category_id
    assert_empty lines
    assert_enters
  end

  test "Undo of a category edit is refused after the earlier category was deleted" do
    edit!(category: @vacation)
    @groceries.update!(deleted: true)
    assert_refused
    assert_equal @vacation.id, @sched.reload.category_id
    assert_enters
  end

  test "Redo of a category edit is refused after that category was deleted" do
    edit!(category: @vacation)
    history_step(:undo)
    @vacation.update!(deleted: true)
    assert_refused(:redo)
    assert_enters
  end

  test "Redo of a split is refused after a line's category was deleted" do
    split!
    history_step(:undo)
    @vacation.update!(deleted: true)
    assert_refused(:redo)
    assert_enters
  end

  test "Undo and Redo are refused when the schedule's transfer account was deleted" do
    edit!(payee: "To/From Savings", category: nil)
    assert_equal @savings.id, @sched.reload.transfer_account_id
    edit!
    @savings.update!(deleted: true)
    assert_refused
    assert_enters

    UndoStep.delete_all
    @savings.update!(deleted: false)
    @sched.reload.update!(date_first: JAN, date_next: JAN)
    edit!(payee: "To/From Savings", category: nil)
    history_step(:undo)
    @savings.update!(deleted: true)
    assert_refused(:redo)
  end

  test "Undo is refused when the schedule's account was deleted" do
    edit!(category: @vacation)
    other = @budget.accounts.create!(name: "Gone", type: "checking", deleted: true)
    step = UndoStep.order(:position).last
    before = step.before
    before["sched"][@sched.id.to_s]["account_id"] = other.id
    step.update!(before_json: JSON.generate(before))
    assert_refused
  end

  test "Undo and Redo are refused when the schedule's payee was combined away" do
    edit!(payee: "Grocer")
    grocer = @sched.reload.payee
    other = @budget.payees.create!(name: "Bakery")
    Payee.transaction { PayeeCombine.new(budget: @budget, payee_ids: [ @payee.public_id, other.public_id ], name: "Bakery").call! }
    assert @payee.reload.deleted
    assert_refused
    assert_equal grocer.id, @sched.reload.payee_id
    assert_enters

    @payee.update!(deleted: false)
    UndoStep.delete_all
    @sched.reload.update!(date_first: JAN, date_next: JAN, payee: grocer)
    edit!
    history_step(:undo)
    @payee.update!(deleted: true)
    assert_refused(:redo)
  end

  test "Undo and Redo are refused when a replaced line's payee was combined away" do
    split!(row(-20_000, category: @groceries, payee: "Airline"), row(-10_000, category: @vacation))
    split!
    airline = @budget.payees.find_by!(name: "Airline")
    Payee.transaction { PayeeCombine.new(budget: @budget, payee_ids: [ airline.public_id, @payee.public_id ], name: "Market").call! }
    assert airline.reload.deleted
    assert_refused
    assert_enters

    UndoStep.delete_all
    airline.update!(deleted: false)
    @sched.reload.update!(date_first: JAN, date_next: JAN)
    split!(row(-20_000, category: @groceries, payee: "Airline"), row(-10_000, category: @vacation))
    history_step(:undo)
    airline.update!(deleted: true)
    assert_refused(:redo)
  end

  test "an old Undo step that would make a split schedule a transfer is refused" do
    @sched.update!(category: nil)
    after = @sched.attributes.slice(*UndoSnapshot::SCHED_FIELDS).as_json
    before = after.merge("payee_id" => @savings.transfer_payee.id, "transfer_account_id" => @savings.id)
    split!
    UndoStep.delete_all
    patch sched_path, params: { expected_date: JAN.iso8601, scheduled_transaction: { date: JAN.iso8601, frequency: "monthly", payee: "Market", memo: "sched split" } }, headers: TURBO
    step = UndoStep.sole
    step.update!(before_json: JSON.generate({ "tx" => {}, "sub" => {}, "sched" => { @sched.id.to_s => before } }),
      after_json: JSON.generate({ "tx" => {}, "sub" => {}, "sched" => { @sched.id.to_s => @sched.reload.attributes.slice(*UndoSnapshot::SCHED_FIELDS).as_json } }))

    assert_refused
    assert_nil @sched.reload.transfer_account_id
    assert_enters
    assert_equal [ -30_000, 0 ], [ balance, balance(@savings) ]
    assert_empty rows.where(account_id: @savings.id)
  end

  test "a schedule that is both a split and a transfer is refused by Enter Now and left by the job" do
    split!
    @sched.update!(transfer_account: @savings, payee: @savings.transfer_payee)
    enter!
    assert_redirected_to register_path
    assert_equal "That schedule is both a split and a transfer, so it cannot be entered.", flash[:alert]

    @sched.update!(date_first: TODAY, date_next: TODAY)
    ScheduledPosting.run!
    assert_empty rows
    assert_equal TODAY, @sched.reload.date_next
  end

  { closed: "closed, so it cannot be entered.", deleted: "deleted, so it cannot be entered." }.each do |state, ending|
    test "a line's #{state} transfer account: Enter Now refuses and the job leaves the schedule" do
      split!(row(-20_000, category: @groceries), row(-10_000, payee: "To/From Savings"))
      @savings.update!(state => true)
      enter!
      assert_redirected_to register_path
      assert_match(/\AThe transfer account of that schedule (is|was) #{Regexp.escape(ending)}\z/, flash[:alert])

      @sched.update!(date_first: TODAY, date_next: TODAY)
      before = @sched.reload.attributes
      ScheduledPosting.run!
      assert_empty rows
      assert_equal before, @sched.reload.attributes
    end
  end

  test "an account that a live split line transfers to cannot be deleted" do
    target = Account.open!(budget: @budget, attributes: { "name" => "Rainy day", "type" => "savings", "balance" => 5_000 })
    assert_nil target.delete_blocker
    split!(row(-20_000, category: @groceries), row(-10_000, payee: "To/From Rainy day"))
    assert_match "scheduled items", target.reload.delete_blocker
    split!
    assert_nil target.reload.delete_blocker
  end

  test "category deletion counts a split schedule's live lines and not its replaced ones" do
    split!
    assert_equal 1, CategoryRemoval.impact([ @vacation ])[:scheduled_transactions]
    split!(row(-30_000, category: @groceries))
    assert_equal 0, CategoryRemoval.impact([ @vacation ])[:scheduled_transactions]
  end

  test "plan copy, payee combine and the export keep a split schedule whole" do
    split!(row(-20_000, category: @groceries, payee: "Airline"), row(-10_000, category: @vacation))
    split!(row(-25_000, category: @groceries, payee: "Airline"), row(-5_000, category: @vacation))

    post export_selected_users_budget_account_transactions_path(@budget.public_id, @account.public_id), params: { scheduled_ids: [ @sched.public_id ] }
    assert_response :success
    assert_match "25.00", response.body
    assert_no_match "20.00", response.body

    airline = @budget.payees.find_by!(name: "Airline")
    Payee.transaction { PayeeCombine.new(budget: @budget, payee_ids: [ airline.public_id, @payee.public_id ], name: "Market").call! }
    assert_equal @payee.id, @sched.reload.lines.first.payee_id

    assert_empty PlanLifecycle.carry_blockers(@budget)
  end
end
