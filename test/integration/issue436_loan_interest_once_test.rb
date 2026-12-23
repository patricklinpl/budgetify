require "test_helper"

# #436 A month's estimated loan interest is held back exactly once while the
# loan has a payment in that month, however the payments were entered, edited,
# deleted or undone [inferred: YNAB computes it on the server]. Which payment
# carries it, the Undo refusals and the repair of old rows are [engineering].
#
# A loan at -500.00 and 5% has 2.08 of interest a month.
class Issue436LoanInterestOnceTest < ActionDispatch::IntegrationTest
  NOVEMBER = Date.new(2026, 11, 20)
  DECEMBER = Date.new(2026, 12, 10)

  setup do
    Rails.cache.clear
    travel_to Date.new(2026, 12, 16)
    @user = User.create!(email_address: "loan436@example.test", password: "password123")
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Loan plan")
    @checking = open_account("Checking", "checking", 2_000_000)
    @savings = open_account("Savings", "savings", 2_000_000)
    @loan = open_account("Auto Loan", "autoLoan", -500_000, "interest_rate" => 5)
    @other = open_account("Other Loan", "autoLoan", -1_200_000, "interest_rate" => 5)
    @mortgage = open_account("Mortgage", "mortgage", -1_000_000, "interest_rate" => 5, "escrow" => 20_000)
    token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    @api = { "Authorization" => "Bearer #{token}" }
  end

  teardown do
    travel_back
    Rails.cache.clear
  end

  def open_account(name, type, balance, extra = {})
    Account.open!(budget: @plan, attributes: { "name" => name, "type" => type, "balance" => balance }.merge(extra))
  end

  def history(token = "model") = UndoHistory.new(user: @user, budget: @plan, session_key: "test", token: token)

  def writer(token = "model") = TransactionWriter.new(@plan.reload, history: token && history(token))

  def pay(amount, date: DECEMBER, loan: @loan, from: @checking, token: "model")
    Transaction.transaction do
      w = writer(token)
      w.persist_new!(w.build("account_id" => from.public_id, "date" => date.iso8601, "amount" => -amount,
        "payee_id" => loan.transfer_payee.public_id, "cleared" => "cleared"))
    end
  end

  def edit(row, attributes, move_to: nil, token: "model")
    Transaction.transaction { writer(token).update!(row.reload, attributes, rebuild_subs: false, move_to_account: move_to) }
  end

  def remove(row, token: "model")
    Transaction.transaction { writer(token).destroy!(row.reload) }
  end

  def record_interest(amount = 2_000, date: DECEMBER, loan: @loan)
    loan.reload.record_loan_activity!(kind: "interest", amount: amount, date: date, history: history)
  end

  def undo(token = "model") = history(token).undo!
  def redo_step(token = "model") = history(token).redo!

  def assert_refused(token = "model", direction: :undo)
    state = snapshot
    error = assert_raises(UndoHistory::Refused) { direction == :undo ? undo(token) : redo_step(token) }
    assert_equal UndoHistory::STALE, error.message
    assert_equal state, snapshot, "a refused step changed something"
  end

  def snapshot
    rows = @plan.transactions.not_deleted.order(:id).map { |row| row.attributes.slice(*UndoSnapshot::TX_FIELDS).merge("id" => row.id, "loan_kind" => row.loan_kind) }
    [ rows, @plan.accounts.order(:id).pluck(:id, :balance, :cleared_balance, :uncleared_balance) ]
  end

  def assert_balance(expected, loan = @loan)
    assert_equal expected, loan.reload.balance
    assert_equal loan.transactions.not_deleted.sum(:amount), loan.balance, "balance is not the sum of the rows"
  end

  def held(kind = "interest_estimated", loan = @loan)
    loan.transactions.not_deleted.where(loan_kind: kind).order(:date, :id).pluck(:amount)
  end

  def held_by(source, loan = @loan)
    -loan.loan_payment_side_rows_for(source.reload).where(loan_kind: "interest_estimated").sum(:amount)
  end

  def assert_step(before, after, loan: @loan)
    assert_balance before, loan
    yield
    assert_balance after, loan
    undo
    assert_balance before, loan
    redo_step
    assert_balance after, loan
  end

  def month_of(date = DECEMBER, loan = @loan) = LoanMonth.of(loan.id, date)

  # ---- the two cases of the issue ----

  test "case 1: deleting the first of two payments leaves -452.08" do
    first = pay(50_000, date: DECEMBER)
    second = pay(50_000, date: DECEMBER + 1)
    assert_step(-402_080, -452_080) { remove(first) }
    assert_equal 2_080, held_by(second)
  end

  test "case 2: Undo of a delete is refused once another session's payment holds the interest" do
    first = pay(50_000)
    remove(first)
    assert_balance(-500_000)
    second = pay(50_000, token: "elsewhere")
    assert_refused
    assert_balance(-452_080)
    assert_equal 2_080, held_by(second)
  end

  test "case 2 through the browser: the refusal says why" do
    post users_budget_account_transactions_path(@plan.public_id, @checking.public_id), params: form(50_000)
    row = @checking.transactions.not_deleted.where.not(transfer_account_id: nil).sole
    delete users_budget_account_transaction_path(@plan.public_id, @checking.public_id, row.public_id)
    elsewhere = open_session
    elsewhere.post session_path, params: { email_address: @user.email_address, password: "password123" }
    elsewhere.post users_budget_account_transactions_path(@plan.public_id, @checking.public_id), params: form(50_000)
    assert_balance(-452_080)
    post users_budget_undo_path(@plan.public_id)
    assert_equal UndoHistory::STALE, flash[:undo_status]
    assert_balance(-452_080)
  end

  def form(amount)
    { transaction: { date: DECEMBER.iso8601, payee: "Payment: Auto Loan", category_id: "", memo: "",
                     outflow: format("%.2f", amount / 1000.0), inflow: "" } }
  end

  test "two payments of 50.00 leave -402.08" do
    pay(50_000)
    assert_step(-452_080, -402_080) { pay(50_000) }
    assert_equal [ -2_080 ], held
  end

  # ---- which payment carries it ----

  test "a payment smaller than the interest holds what it can and the next the rest" do
    small = pay(1_000, date: DECEMBER)
    large = pay(50_000, date: DECEMBER + 1)
    assert_balance(-451_080)
    assert_equal [ 1_000, 1_080 ], [ held_by(small), held_by(large) ]
    assert_step(-451_080, -452_080) { remove(small) }
    assert_equal 2_080, held_by(large)
  end

  test "three payments: missing interest goes to the earliest with room, by date then id" do
    a = pay(50_000, date: DECEMBER)
    b = pay(1_500, date: DECEMBER - 5)
    c = pay(50_000, date: DECEMBER - 5)
    assert_equal [ 2_080, 0, 0 ], [ held_by(a), held_by(b), held_by(c) ]
    remove(a)
    assert_equal [ 1_500, 580 ], [ held_by(b), held_by(c) ]
    assert_balance(-500_000 + 51_500 - 2_080)
  end

  test "rows that already add up are not touched" do
    pay(50_000, date: DECEMBER)
    ids = month_of.side_rows.ids
    pay(50_000, date: DECEMBER - 5)
    assert_equal ids, month_of.side_rows.ids
  end

  test "too much is taken from the latest payment first" do
    a = pay(50_000, date: DECEMBER - 5)
    b = pay(50_000, date: DECEMBER)
    Transaction.transaction do
      row = @loan.reload.build_loan_payment_side_row("interest_estimated", 1_000, b.date, b.reload.loan_request_id || "seed", "cleared")
      b.update!(loan_request_id: "seed") if b.loan_request_id.blank?
      row.save!
      row.apply_amounts!(+1)
    end
    c = pay(50_000, date: DECEMBER + 2)
    assert_equal [ 2_080, 0, 0 ], [ held_by(a), held_by(b), held_by(c) ]
    assert_balance(-352_080)
  end

  [ [ 0, 1, 2 ], [ 0, 2, 1 ], [ 1, 0, 2 ], [ 1, 2, 0 ], [ 2, 0, 1 ], [ 2, 1, 0 ] ].each do |order|
    test "deleting three payments in the order #{order.join(', ')} keeps the rule and undoes exactly" do
      rows = [ pay(1_500, date: DECEMBER - 2), pay(50_000, date: DECEMBER - 1), pay(30_000, date: DECEMBER) ]
      states = [ snapshot ]
      order.each do |index|
        remove(rows[index])
        assert month_of.settled?
        states << snapshot
      end
      assert_balance(-500_000)
      assert_empty held
      states.reverse.drop(1).each do |state|
        undo
        assert_equal state, snapshot
      end
      states.drop(1).each do |state|
        redo_step
        assert_equal state, snapshot
      end
    end
  end

  # ---- edits ----

  test "an edit of the carrying payment's amount below the interest moves the rest to the next" do
    first = pay(50_000, date: DECEMBER)
    second = pay(50_000, date: DECEMBER + 1)
    assert_step(-402_080, -451_080) { edit(first, { "amount" => -1_000 }) }
    assert_equal [ 1_000, 1_080 ], [ held_by(first), held_by(second) ]
  end

  test "an edit of an amount that leaves the sum right keeps the rows" do
    first = pay(50_000)
    ids = month_of.side_rows.ids
    assert_step(-452_080, -402_080) { edit(first, { "amount" => -100_000 }) }
    assert_equal ids, month_of.side_rows.ids
  end

  test "moving the carrying payment to another month and back settles both months" do
    first = pay(50_000, date: DECEMBER)
    second = pay(50_000, date: DECEMBER + 1)
    edit(first, { "date" => NOVEMBER.iso8601 })
    assert month_of(NOVEMBER).settled?
    assert month_of.settled?
    assert_equal 1_880, held_by(second), "December starts from November's new balance"
    assert_equal 2_080, held_by(first)
    away = snapshot
    edit(first, { "date" => DECEMBER.iso8601 })
    assert month_of(NOVEMBER).settled?
    assert month_of.settled?
    assert_equal [ 200, 1_880 ], [ held_by(first), held_by(second) ], "only what was missing is added"
    assert_balance(-402_080)
    undo
    assert_equal away, snapshot
    undo
    assert_balance(-402_080)
    assert_equal [ 2_080, 0 ], [ held_by(first), held_by(second) ]
  end

  test "a source account change keeps the interest where it is" do
    first = pay(50_000)
    pay(50_000, date: DECEMBER + 1)
    ids = month_of.side_rows.ids
    assert_step(-402_080, -402_080) { edit(first, {}, move_to: @savings) }
    assert_equal ids, month_of.side_rows.ids
  end

  test "moving the carrying payment to another loan settles both loans" do
    first = pay(50_000, date: DECEMBER)
    second = pay(50_000, date: DECEMBER + 1)
    assert_step(-402_080, -452_080) { edit(first, { "payee_id" => @other.transfer_payee.public_id }) }
    assert_equal 2_080, held_by(second)
    assert_balance(-1_155_000, @other)
    assert_equal [ -5_000 ], held("interest_estimated", @other)
  end

  test "a memo, flag or cleared change changes no balance and derives nothing" do
    first = pay(50_000)
    pay(50_000, date: DECEMBER + 1)
    ids = month_of.side_rows.ids
    edit(first, { "memo" => "rent", "flag_color" => "red" })
    edit(first, { "cleared" => "uncleared" })
    assert_equal ids, month_of.side_rows.ids
    assert_balance(-402_080)
  end

  test "a memo change of an older transfer without rows gives it none" do
    row = legacy_payment
    edit(row, { "memo" => "december" })
    assert_balance(-450_000)
    assert_empty held
  end

  test "a change in an earlier month does not derive a later month again [engineering]" do
    pay(50_000, date: DECEMBER)
    ids = month_of.side_rows.ids
    pay(100_000, date: NOVEMBER)
    assert_equal ids, month_of.side_rows.ids
  end

  test "a closed loan's other payment gets nothing new" do
    first = pay(50_000, date: DECEMBER)
    second = pay(50_000, date: DECEMBER + 1)
    @loan.reload.close!
    remove(first)
    assert_equal 0, held_by(second)
    assert_empty held
  end

  # ---- recorded interest ----

  test "recording actual interest between payments removes the estimate, deleting it restores it" do
    first = pay(50_000, date: DECEMBER - 3)
    interest = record_interest(2_000)
    assert_balance(-452_000)
    assert_empty held
    pay(50_000, date: DECEMBER + 1)
    assert_balance(-402_000)
    assert_empty held
    assert_step(-402_000, -402_080) { remove(interest) }
    assert_equal 2_080, held_by(first)
    assert_equal [ -2_080 ], held
  end

  test "Undo and Redo of recording interest [engineering]" do
    pay(50_000)
    assert_step(-452_080, -452_000) { record_interest(2_000) }
  end

  [ false, true ].each do |legacy|
    test "Undo of actual interest refuses a second session's interest (legacy image: #{legacy}) [engineering]" do
      pay(50_000)
      first_session = UndoHistory.new(user: @user, budget: @plan, session_key: "first-browser", token: "loan")
      second_session = UndoHistory.new(user: @user, budget: @plan, session_key: "second-browser", token: "loan")
      [ first_session, second_session ].each do |session|
        @loan.reload.record_loan_activity!(kind: "interest", amount: 2_000, date: DECEMBER, history: session)
      end
      use_legacy_loan_images(first_session.steps.last) if legacy
      assert_balance(-454_000)
      assert_equal [ -2_000, -2_000 ], held("interest")
      assert_empty held

      before = snapshot
      error = assert_raises(UndoHistory::Refused) { first_session.undo! }
      assert_equal UndoHistory::STALE, error.message
      assert_equal before, snapshot, "a refused Undo changed the register or balances"
      assert first_session.can_undo?
      assert_not first_session.can_redo?

      second_session.undo!
      assert_balance(-452_000)
      assert_empty held
      first_session.undo!
      assert_balance(-452_080)
      assert_equal [ -2_080 ], held
      first_session.redo!
      assert_balance(-452_000)
      assert_empty held
    end
  end

  test "Undo and Redo of actual interest still accept old Boolean loan images [engineering]" do
    pay(50_000)
    record_interest(2_000)
    step = use_legacy_loan_images(history.steps.order(:position).last)
    assert_equal [ false, true ], [ step.before, step.after ].map { |image| image.dig(LoanStep::KEY, month_of.key, "basis", "interest_recorded") }

    undo
    assert_balance(-452_080)
    assert_equal [ -2_080 ], held
    assert_empty held("interest")
    redo_step
    assert_balance(-452_000)
    assert_empty held
    assert_equal [ -2_000 ], held("interest")
  end

  def use_legacy_loan_images(step)
    before, after = [ step.before, step.after ].map do |image|
      image.fetch(LoanStep::KEY).each_value do |month|
        basis = month.fetch("basis")
        ids = basis.delete("recorded_interest_ids")
        basis["interest_recorded"] = ids.any? if ids
      end
      JSON.generate(image)
    end
    step.update!(before_json: before, after_json: after)
    step
  end

  test "moving recorded interest to another month settles both months" do
    pay(50_000, date: DECEMBER)
    interest = record_interest(2_000)
    edit(interest, { "date" => NOVEMBER.iso8601 })
    assert_equal 1, held.size
    assert month_of.settled?
    edit(interest, { "date" => DECEMBER.iso8601 })
    assert_empty held
  end

  # ---- escrow ----

  test "a mortgage keeps escrow per payment while the interest moves" do
    first = pay(120_000, date: DECEMBER, loan: @mortgage)
    second = pay(22_000, date: DECEMBER + 1, loan: @mortgage)
    assert_equal [ -4_170 ], held("interest_estimated", @mortgage)
    assert_equal [ -20_000, -20_000 ], held("escrow", @mortgage)
    before = @mortgage.reload.balance
    assert_step(before, -1_000_000 + 22_000 - 4_170 - 17_830, loan: @mortgage) { remove(first) }
    assert_equal 4_170, held_by(second, @mortgage)
    assert_equal [ -17_830 ], held("escrow", @mortgage)
  end

  test "escrow grows back when the interest leaves a payment whose room limited it" do
    pay(22_000, date: DECEMBER + 1, loan: @mortgage)
    assert_equal [ -17_830 ], held("escrow", @mortgage)
    pay(120_000, date: DECEMBER, loan: @mortgage)
    interest = record_interest(4_000, loan: @mortgage)
    assert_empty held("interest_estimated", @mortgage)
    remove(interest)
    assert_equal [ -4_170 ], held("interest_estimated", @mortgage)
    assert month_of(DECEMBER, @mortgage).settled?
  end

  # ---- other writers between a step and its Undo ----

  test "a posted schedule between a delete and its Undo makes the Undo refuse" do
    first = pay(50_000)
    remove(first)
    @plan.scheduled_transactions.create!(account: @checking, date_first: Date.current, date_next: Date.current, frequency: "monthly",
      amount: -50_000, payee: @loan.transfer_payee, transfer_account: @loan)
    ScheduledPosting.run!
    assert_balance(-452_080)
    assert_refused
  end

  test "a v1 payment that holds nothing between a payment and its Undo makes the Undo refuse" do
    first = pay(50_000)
    post "/v1/plans/#{@plan.public_id}/transactions", headers: @api, as: :json,
      params: { transaction: { account_id: @checking.public_id, date: DECEMBER.iso8601, amount: -50_000, payee_id: @loan.transfer_payee.public_id } }
    assert_response :created
    assert_equal 2_080, held_by(first)
    assert_refused
    assert_balance(-402_080)
  end

  test "a v1 payment that holds nothing between a delete and its Redo makes the Redo refuse" do
    pay(50_000, token: "elsewhere")
    second = pay(50_000, date: DECEMBER + 1)
    remove(second)
    undo
    api = @plan.transactions.not_deleted.where(account_id: @checking.id).where.not(transfer_account_id: nil).order(:id).first
    delete "/v1/plans/#{@plan.public_id}/transactions/#{api.public_id}", headers: @api
    assert_response :ok
    assert_refused(direction: :redo)
  end

  test "a v1 write in another month leaves the Undo alone" do
    first = pay(50_000)
    remove(first)
    pay(50_000, date: NOVEMBER, token: nil)
    undo
    assert month_of(NOVEMBER).settled?
    assert_equal 2_080, held_by(first)
  end

  test "Undo of Enter Now restores rows of another payment that the posting settled" do
    first = legacy_payment
    scheduled = @plan.scheduled_transactions.create!(account: @checking, date_first: Date.current + 3, date_next: Date.current + 3, frequency: "monthly",
      amount: -50_000, payee: @loan.transfer_payee, transfer_account: @loan)
    before = snapshot
    ScheduledEntry.new(@plan.reload, history: history).enter_now!(scheduled)
    assert_balance(-402_080)
    assert_equal 2_080, held_by(first)
    undo
    assert_equal before, snapshot
  end

  # ---- a month that is off its target before the step ----

  def change_rate(rate) = @loan.reload.update!(interest_rate: rate)

  test "Undo is refused when the rate changed and another session paid, through the browser" do
    post users_budget_account_transactions_path(@plan.public_id, @checking.public_id), params: form(50_000)
    elsewhere = open_session
    elsewhere.post session_path, params: { email_address: @user.email_address, password: "password123" }
    elsewhere.post users_budget_account_transactions_path(@plan.public_id, @checking.public_id), params: form(50_000).deep_merge(transaction: { date: (DECEMBER + 1).iso8601 })
    assert_balance(-402_080)
    change_rate(6)
    post users_budget_undo_path(@plan.public_id)
    assert_equal UndoHistory::STALE, flash[:undo_status]
    assert_balance(-402_080)
  end

  test "Undo is refused when a v1 payment in an earlier month moved the target" do
    pay(50_000)
    post "/v1/plans/#{@plan.public_id}/transactions", headers: @api, as: :json,
      params: { transaction: { account_id: @checking.public_id, date: (DECEMBER + 1).iso8601, amount: -50_000, payee_id: @loan.transfer_payee.public_id } }
    pay(100_000, date: NOVEMBER, token: nil)
    assert_refused
  end

  test "Undo is refused when a fee in an earlier month moved the target" do
    pay(50_000)
    pay(50_000, date: DECEMBER + 1, token: "elsewhere")
    @loan.reload.record_loan_activity!(kind: "fee", amount: 25_000, date: NOVEMBER, history: history("elsewhere"))
    assert_refused
  end

  test "an old step without an image is refused when a rate edit would make it hold twice" do
    first = pay(50_000)
    remove(first)
    pay(50_000, token: "elsewhere")
    change_rate(6)
    forget_images
    assert_refused
    assert_equal [ -2_080 ], held
  end

  test "an old step without an image is refused when an earlier month's payment would leave it out" do
    pay(50_000)
    pay(50_000, date: DECEMBER + 1, token: "elsewhere")
    pay(50_000, date: NOVEMBER, token: "elsewhere")
    forget_images
    assert_refused
  end

  test "a month that was off may come nearer its target, never further and never across it" do
    pay(50_000)
    change_rate(3) # target 1.25, held 2.08: 0.83 over
    month = month_of
    assert_equal 830, month.gap
    assert month.no_worse_than?(830, 2_080)
    assert month.no_worse_than?(1_000, 2_080)
    assert_not month.no_worse_than?(500, 2_080)
    assert_not month.no_worse_than?(-830, 2_080)
    assert_not month.no_worse_than?(-2_000, 2_080)
    assert_not month.no_worse_than?(830, 3_000), "held interest fell"
  end

  test "an Undo that leaves only a small payment's interest is refused when the held interest falls" do
    pay(50_000)
    pay(1_000, token: "elsewhere")
    change_rate(10) # target 4.16 of 51.00: held 2.08, gap -2.08
    assert_refused
    assert_equal [ -2_080 ], held
  end

  test "a rate edit between a step and its Undo and Redo does not stop them" do
    pay(50_000)
    change_rate(6)
    undo
    assert_balance(-500_000)
    redo_step
    assert_equal [ -2_080 ], held
  end

  test "a memo, a flag and a cleared change next to a rate edit still undo [D4b]" do
    first = pay(50_000)
    other = pay(50_000, date: DECEMBER + 1, token: nil)
    edit(other, { "memo" => "later", "cleared" => "uncleared" }, token: nil)
    change_rate(6)
    remove(first)
    undo
    assert_equal 2_080, held_by(first)
  end

  # Counts of `main`, which has no loan step, were 77, 47, 47 and 32. #456 reads
  # the lines of the row opposite a transfer (one query more for a transfer's edit
  # and delete) and reads a row's lines once where two queries did (two fewer for
  # an expense's edit). Not more than one more for either.
  EXPECTED_QUERIES = { edit_transfer: 78, edit_expense: 45, delete_transfer: 48, delete_expense: 32 }.freeze

  # Counts of Undo on `main`: expense 20, cash transfer 34. A step with no row that
  # has a transfer account or a loan_kind does no loan query; a transfer needs
  # one to learn that neither account is a loan.
  EXPECTED_UNDO_QUERIES = { expense: 20, transfer: 35 }.freeze

  # A write with nothing to do with a loan costs what it did before #436.
  def queries
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end

  test "a write that has nothing to do with a loan costs what it did before" do
    transfer = Transaction.transaction do
      w = writer
      w.persist_new!(w.build("account_id" => @checking.public_id, "date" => DECEMBER.iso8601, "amount" => -5_000,
        "payee_id" => @savings.transfer_payee.public_id, "cleared" => "cleared"))
    end
    expense = Transaction.transaction do
      w = writer
      w.persist_new!(w.build("account_id" => @checking.public_id, "date" => DECEMBER.iso8601, "amount" => -3_000, "cleared" => "cleared"))
    end
    edit(transfer, { "memo" => "warm" }) # the first write loads what the others reuse
    counts = {
      edit_transfer: queries { edit(transfer, { "memo" => "x" }) },
      edit_expense: queries { edit(expense, { "memo" => "x" }) },
      delete_transfer: queries { remove(transfer) },
      delete_expense: queries { remove(expense) }
    }
    assert_equal EXPECTED_QUERIES, counts
  end

  test "a payment edit costs the same however many payments the loan has in other months" do
    december = pay(50_000)
    edit(december, { "amount" => -51_000 }) # the first write loads what the others reuse
    before = queries { edit(december, { "amount" => -52_000 }) }
    others = (1..10).map { |back| pay(10_000, date: DECEMBER << back) }
    edit(december, { "amount" => -52_500 }) # takes the interest of the new starting balance
    others.each { |row| assert_operator held_by(row), :>, 0 }
    assert_equal before, queries { edit(december, { "amount" => -53_000 }) }
  end

  # ---- steps recorded before the images existed ----

  def forget_images
    UndoStep.find_each do |step|
      step.update!(before_json: step.before.except(LoanStep::KEY).to_json, after_json: step.after.except(LoanStep::KEY).to_json)
    end
  end

  test "an old step without an image still undoes and redoes" do
    pay(50_000)
    forget_images
    undo
    assert_balance(-500_000)
    redo_step
    assert_balance(-452_080)
  end

  test "an old step without an image refuses when it would hold the interest twice" do
    first = pay(50_000)
    remove(first)
    forget_images
    pay(50_000, token: nil)
    assert_refused
    assert_balance(-452_080)
  end

  test "an old step without an image refuses when it would leave the interest out" do
    pay(50_000)
    forget_images
    pay(50_000, token: nil)
    assert_refused
    assert_balance(-402_080)
  end

  # ---- old rows without a link (copied from the shape edits made before #434 left) ----

  def legacy_payment(date: DECEMBER, amount: 50_000, loan: @loan)
    source = @plan.transactions.create!(account: @checking, date: date, amount: -amount,
      payee: loan.transfer_payee, transfer_account: loan, cleared: "cleared")
    mirror = @plan.transactions.create!(account: loan, date: date, amount: amount,
      payee: @checking.transfer_payee, transfer_account: @checking, transfer_transaction: source, cleared: "cleared")
    source.update!(transfer_transaction: mirror)
    [ source, mirror ].each { |row| row.reload.apply_amounts!(+1) }
    source.reload
  end

  def unlinked_row(date: DECEMBER, amount: 2_080, kind: "interest_estimated", loan: @loan)
    row = @plan.transactions.create!(account: loan.reload, date: date, amount: -amount, cleared: "cleared", approved: true, loan_kind: kind)
    row.apply_amounts!(+1)
    row
  end

  test "an old row on a date with one payment is linked, so an amount edit does not add a second" do
    payment = legacy_payment
    row = unlinked_row
    assert_step(-452_080, -402_080) { edit(payment, { "amount" => -100_000 }) }
    assert_equal [ -2_080 ], held
    assert_equal payment.reload.loan_request_id, row.reload.loan_request_id.split("#").first
  end

  test "a bulk v1 move of two old payments on one date leaves no row behind" do
    first = legacy_payment
    second = legacy_payment
    unlinked_row
    patch "/v1/plans/#{@plan.public_id}/transactions", headers: @api, as: :json,
      params: { transactions: [ first, second ].map { |row| { id: row.public_id, date: NOVEMBER.iso8601 } } }
    assert_response :ok
    assert_empty month_of.side_rows
    assert_equal 2_080, held_by(first, @loan) + held_by(second, @loan)
    assert_balance(-500_000 + 100_000 - 2_080)
  end

  test "an old row on a date with one payment leaves with the payment" do
    payment = legacy_payment
    unlinked_row
    assert_step(-452_080, -500_000) { remove(payment) }
    assert_empty held
  end

  test "an old escrow row on a date with one payment leaves with the payment" do
    payment = legacy_payment
    unlinked_row(kind: "escrow", amount: 5_000)
    remove(payment)
    assert_balance(-500_000)
  end

  test "an old row on a date with no payment stays and counts as held interest" do
    row = unlinked_row(date: DECEMBER - 4)
    payment = pay(50_000)
    assert_balance(-452_080)
    assert_equal [ -2_080 ], held
    remove(payment)
    assert_nil row.reload.loan_request_id
    assert_not row.deleted
  end

  # A payment owns only the held-back rows in its own month, and an old row is
  # linked only before a write changes anything (never from the middle of one).
  def browser_pay(amount, date)
    post users_budget_account_transactions_path(@plan.public_id, @checking.public_id),
      params: form(amount).deep_merge(transaction: { date: date.iso8601 })
    @checking.transactions.not_deleted.where(date: date, amount: -amount).where.not(transfer_account_id: nil).order(:id).last
  end

  def browser_move(row, date, amount: nil)
    outflow = format("%.2f", (amount || -row.reload.amount) / 1000.0)
    patch users_budget_account_transaction_path(@plan.public_id, @checking.public_id, row.public_id),
      params: { transaction: form(0)[:transaction].merge(date: date.iso8601, outflow: outflow) }
  end

  def browser_undo = post(users_budget_undo_path(@plan.public_id))

  def browser_delete(row) = delete(users_budget_account_transaction_path(@plan.public_id, @checking.public_id, row.public_id))

  def link_scenario
    row = unlinked_row(date: DECEMBER)
    december = browser_pay(50_000, DECEMBER + 4)
    november = browser_pay(50_000, NOVEMBER)
    assert_balance(-404_160)
    browser_move(november, DECEMBER)
    assert_balance(-402_080)
    browser_undo
    assert_balance(-404_160)
    [ row, december, november ]
  end

  test "an old row is not linked by a move, so deleting the moved payment keeps the other month's interest" do
    row, _december, november = link_scenario
    assert_nil row.reload.loan_request_id
    browser_delete(november)
    assert_balance(-452_080)
  end

  test "an amount edit as the last step keeps the other month's interest" do
    _row, _december, november = link_scenario
    browser_move(november, NOVEMBER, amount: 30_000)
    assert_equal [ -2_080 ], held.last(1)
    assert_equal 2_080, -@loan.transactions.not_deleted.where(loan_kind: "interest_estimated", date: DECEMBER.all_month).sum(:amount)
  end

  test "move, memo edit, two Undos and a delete keep the other month's interest" do
    _row, _december, november = link_scenario
    browser_move(november, DECEMBER)
    patch users_budget_account_transaction_path(@plan.public_id, @checking.public_id, november.public_id),
      params: { transaction: form(0)[:transaction].merge(date: DECEMBER.iso8601, outflow: "50.00", memo: "x") }
    browser_undo
    browser_undo
    browser_delete(november)
    assert_balance(-452_080)
  end

  # A payment owns every live held-back row linked to it, in any month.
  test "a payment's rows are all the live held-back rows linked to it, in any month" do
    payment = pay(50_000)
    other = unlinked_row(date: NOVEMBER)
    other.update!(loan_request_id: "#{payment.reload.loan_request_id}#interest_estimated#g2")
    assert_includes writer.send(:loan_rows_for, payment).map(&:id), other.id
  end

  # The table of the fourth review: the held-back row sits in another month
  # than its payment, made by a v1 PUT of the row's date, or by old data.
  def payment_with_row_in_november(how, loan: @loan)
    if how == :v1
      payment = pay(50_000, loan: loan)
      rows = loan.transactions.not_deleted.where(loan_kind: Account::LOAN_PAYMENT_SIDE_KINDS).to_a
      rows.each do |row|
        put "/v1/plans/#{@plan.public_id}/transactions/#{row.public_id}", headers: @api, as: :json,
          params: { transaction: { date: NOVEMBER.iso8601 } }
        assert_response :ok
      end
    else
      payment = legacy_payment(loan: loan)
      payment.update!(loan_request_id: SecureRandom.uuid)
      kinds = loan == @mortgage ? { "interest_estimated" => 4_170, "escrow" => 20_000 } : { "interest_estimated" => 2_080 }
      kinds.each do |kind, amount|
        row = unlinked_row(date: NOVEMBER, amount: amount, kind: kind, loan: loan)
        row.update!(loan_request_id: loan.side_row_request_id(payment.loan_request_id, kind))
      end
    end
    assert_equal [ NOVEMBER ], loan.transactions.not_deleted.where(loan_kind: Account::LOAN_PAYMENT_SIDE_KINDS).pluck(:date).uniq
    payment.reload
  end

  [ :v1, :old ].each do |how|
    test "#{how}: deleting a payment whose row is in another month removes the row, with Undo and Redo" do
      payment = payment_with_row_in_november(how)
      before = @loan.reload.balance
      assert_step(before, -500_000) { remove(payment) }
      assert_empty held
    end

    test "#{how}: deleting a mortgage payment removes the interest and escrow rows in another month, with Undo and Redo" do
      payment = payment_with_row_in_november(how, loan: @mortgage)
      assert_step(@mortgage.reload.balance, -1_000_000, loan: @mortgage) { remove(payment) }
      assert_empty held("escrow", @mortgage)
    end

    test "#{how}: an amount edit holds the interest once, with Undo and Redo" do
      payment = payment_with_row_in_november(how)
      before = @loan.reload.balance
      assert_step(before, -442_080) { edit(payment, { "amount" => -60_000 }) }
      assert_equal [ -2_080 ], held
    end

    test "#{how}: derived interest in another month follows the loan side, not the checking side" do
      payment = payment_with_row_in_november(how)
      loan_side = payment.transfer_transaction
      balance = @loan.reload.balance
      rows = -> { @loan.transactions.not_deleted.where(loan_kind: "interest_estimated").pluck(:cleared) }
      assert_equal [ "cleared" ], rows.call
      assert_step(balance, balance) { edit(payment, { "cleared" => "uncleared" }) }
      assert_equal "cleared", loan_side.reload.cleared
      assert_equal [ "cleared" ], rows.call

      edit(loan_side, { "cleared" => "uncleared" })
      assert_equal [ "uncleared" ], rows.call
      undo
      assert_equal [ "cleared" ], rows.call
      redo_step
      assert_equal [ "uncleared" ], rows.call
    end
  end

  test "deleting a payment whose row is in another month leaves the interest of the payment still there" do
    payment_with_row_in_november(:old)
    pay(50_000, date: DECEMBER + 3)
    december = month_of.held
    assert_operator december, :>, 0
    remove(@plan.transactions.not_deleted.where(account: @checking, date: DECEMBER).where.not(transfer_account_id: nil).first)
    assert_empty month_of(NOVEMBER).side_rows
    assert month_of.settled?
    assert_operator month_of.held, :>, 0
    assert_balance(-500_000 + 50_000 - month_of.held)
  end

  # An old row whose link names no live payment counts as an old row without a
  # link: a later write on its date links it to the one payment there.
  test "a link left by a payment that two Undos removed is taken over by the next payment" do
    unlinked_row
    payment = pay(50_000)
    edit(payment, { "memo" => "x" })
    undo
    undo
    again = pay(50_000)
    edit(again, { "memo" => "y" })
    assert_balance(-452_080)
    remove(again)
    assert_balance(-500_000)
    assert_empty held
  end

  test "a held-back row written to by v1 itself settles nothing" do
    payment = pay(50_000)
    row = @loan.transactions.not_deleted.find_by!(loan_kind: "interest_estimated")
    put "/v1/plans/#{@plan.public_id}/transactions/#{row.public_id}", headers: @api, as: :json,
      params: { transaction: { amount: -5_000 } }
    assert_response :ok
    assert_equal [ -5_000 ], held
    assert payment.reload
  end

  test "Undo of an expense costs what it costs on main and a cash transfer one query more" do
    w = writer
    expense = Transaction.transaction { w.persist_new!(w.build("account_id" => @checking.public_id, "date" => DECEMBER.iso8601, "amount" => -3_000, "cleared" => "cleared")) }
    expense_undo = queries { undo }
    Transaction.transaction do
      w = writer
      w.persist_new!(w.build("account_id" => @checking.public_id, "date" => DECEMBER.iso8601, "amount" => -5_000,
        "payee_id" => @savings.transfer_payee.public_id, "cleared" => "cleared"))
    end
    transfer_undo = queries { undo }
    assert_equal EXPECTED_UNDO_QUERIES, { expense: expense_undo, transfer: transfer_undo }
    assert expense
  end

  test "an old row on a date with two payments stays and counts as held interest" do
    first = legacy_payment
    legacy_payment
    row = unlinked_row
    edit(first, { "amount" => -60_000 })
    assert_nil row.reload.loan_request_id
    assert_not row.deleted
    assert_equal [ -2_080 ], held
    assert_balance(-500_000 + 110_000 - 2_080)
  end

  # ---- generated histories ----

  # Seeded histories of 6 to 8 steps: payments, edits, deletes and recorded
  # interest in November and December on two loans. After every step the rule
  # holds in each month the step touched; then every step is undone back to
  # the first state and redone to the last. Some histories also get, between
  # steps, a rate edit or a payment or fee in October, which move a month's
  # target without deriving it again; for those the Undo and Redo may refuse,
  # and what they apply must leave every month settled or no further off than
  # it was, on the same side. They come in four tests, so the parallel runner
  # spreads them over its workers. Server knowledge and the query log
  # are not under test and would take much of the time, so both are off.
  4.times do |part|
    test "seeded histories #{part * 20} to #{part * 20 + 19} keep the rule and undo and redo exactly" do
      run_histories((part * 20)...(part * 20 + 20))
      assert_rules_reached
    end
  end

  def run_histories(seeds)
    @gap_checked = 0
    @refused = 0
    RubyVM::YJIT.enable if defined?(RubyVM::YJIT.enable)
    stubbed = [ Account, Transaction ].index_with { |model| model.instance_method(:assign_knowledge) }
    stubbed.each_key { |model| model.define_method(:assign_knowledge) { } }
    original = Budget.instance_method(:next_knowledge!)
    Budget.define_method(:next_knowledge!) { 0 }
    ActiveRecord::Base.logger.silence(Logger::ERROR) do
      seeds.each do |seed|
        # not joinable: a refused step rolls itself back, as it does on its own
        Transaction.transaction(requires_new: true, joinable: false) do
          run_history(Random.new(seed), "seed#{seed}", seed)
          raise ActiveRecord::Rollback
        end
      end
    end
  ensure
    Budget.define_method(:next_knowledge!, original) if original
    stubbed&.each do |model, method|
      model.define_method(:assign_knowledge, method)
      model.send(:private, :assign_knowledge)
    end
  end

  # The histories must reach the gap rule and a refusal, or they check nothing
  # about them.
  def assert_rules_reached
    assert_operator @refused, :>, 0, "no step was refused over these seeds"
    assert_operator @gap_checked, :>, 0, "no month reached the gap rule over these seeds"
  end

  def run_history(random, token, seed)
    payments = []
    interests = []
    loans = [ @loan, @mortgage ]
    dates = [ NOVEMBER, NOVEMBER + 3, DECEMBER, DECEMBER + 3 ]
    amounts = [ 1_000, 1_500, 3_000, 22_000, 50_000 ]
    extras = start_data(seed, dates, payments)
    deleted_links = []
    states = [ snapshot ]
    off = false
    # Some writes come from a second session (its own token), so that Undo and
    # Redo of the first one meet payments it did not write: the gap rule runs
    # and some steps are refused.
    writes = -> { random.rand(3).zero? ? ("#{token}b").tap { off = true } : token }
    random.rand(6..8).times do
      touched = []
      roll = random.rand(10)
      if payments.empty? || roll < 4
        loan, date = loans.sample(random: random), dates.sample(random: random)
        payments << pay(amounts.sample(random: random), date: date, loan: loan, token: writes.call)
        touched << month_of(date, loan)
      elsif roll < 7
        row = payments.sample(random: random).reload
        side = row.transfer_transaction
        touched << month_of(side.date, side.account)
        change = case random.rand(3)
        when 0 then { "amount" => -(amounts - [ -row.amount ]).sample(random: random) }
        when 1 then { "date" => (dates - [ row.date ]).sample(random: random).iso8601 }
        else { "payee_id" => (loans - [ side.account ]).first.transfer_payee.public_id }
        end
        edit(row, change, token: writes.call)
        side = row.reload.transfer_transaction
        touched << month_of(side.date, side.account)
      elsif roll < 9
        row = payments.delete(payments.sample(random: random)).reload
        touched << month_of(row.transfer_transaction.date, row.transfer_transaction.account)
        deleted_links << row.loan_request_id if row.loan_request_id.present?
        remove(row, token: writes.call)
      elsif interests.any? && random.rand(2).zero?
        row = interests.delete(interests.sample(random: random)).reload
        touched << month_of(row.date, row.account)
        Transaction.transaction { writer(writes.call).destroy!(row) }
      else
        loan, date = loans.sample(random: random), dates.sample(random: random)
        interests << loan.reload.record_loan_activity!(kind: "interest", amount: 2_000, date: date, history: history(writes.call))
        touched << month_of(date, loan)
      end
      touched.each do |month|
        # extra rows nobody owns stay held, so a month without payments may hold them alone
        alone = month.loan_sides.empty? && month.side_rows.all? { |held_row| extras.include?(held_row.id) }
        assert month.settled? || alone, "seed #{seed}: #{month.key} holds #{month.held}, expected #{month.target}"
      end
      deleted_links.each do |rid|
        left = Transaction.not_deleted.where(loan_kind: Account::LOAN_PAYMENT_SIDE_KINDS).where("loan_request_id LIKE ?", "#{Transaction.sanitize_sql_like(rid)}#%")
        assert_empty left.ids, "seed #{seed}: a deleted payment still owns live held-back rows"
      end
      states << snapshot
      off = true if random.rand(4).zero? && move_targets(random, loans, token)
    end

    undone = 0
    states.reverse.drop(1).each do |state|
      break unless step_by_gap_rule(seed, off, "Undo", token) { undo(token) }

      undone += 1
      assert_equal state, snapshot, "seed #{seed}: Undo" unless off
    end
    states.drop(1).first(undone).each do |state|
      break unless step_by_gap_rule(seed, off, "Redo", token) { redo_step(token) }

      assert_equal state, snapshot, "seed #{seed}: Redo" unless off
    end
  end

  # Some histories start with a held-back row of 5.00 that no write made: by
  # seed, none; one linked to a live payment in another month; one linked to a
  # payment that is gone; an old row without a link. Returns the ids of the
  # rows a month without payments may hold.
  def start_data(seed, dates, payments)
    date = dates[seed / 4 % dates.size]
    case seed % 4
    when 1
      payment = legacy_payment
      payment.update!(loan_request_id: SecureRandom.uuid)
      row = unlinked_row(date: NOVEMBER, amount: 500)
      row.update!(loan_request_id: @loan.side_row_request_id(payment.loan_request_id, "interest_estimated"))
      payments << payment
      [ row.id ]
    when 2
      row = unlinked_row(date: date, amount: 500)
      row.update!(loan_request_id: "gone-#{seed}#interest_estimated")
      [ row.id ]
    when 3 then [ unlinked_row(date: date, amount: 500).id ]
    else []
    end
  end

  # A rate edit, or a payment or a fee in October, between two steps: the
  # target of later months moves and they are not derived again.
  def move_targets(random, loans, token)
    loan = loans.sample(random: random)
    case random.rand(3)
    when 0 then loan.reload.update!(interest_rate: [ 3, 6, 8 ].sample(random: random))
    when 1 then pay([ 5_000, 40_000 ].sample(random: random), date: Date.new(2026, 10, 20), loan: loan, token: nil)
    else loan.reload.record_loan_activity!(kind: "fee", amount: 15_000, date: Date.new(2026, 10, 21))
    end
    true
  end

  # Runs an Undo or Redo. Returns whether it applied. When some month was off
  # its target, after it applied each month is settled or no further off than
  # before, on the same side, in the months whose payments are not as the step left them; a refusal changes nothing.
  def step_by_gap_rule(seed, off, what, token)
    steps = UndoStep.where(token: token)
    step = what == "Undo" ? steps.where(undone: false).order(:position).last : steps.where(undone: true).order(:position).first
    return false unless step

    left = what == "Undo" ? step.after : step.before
    months = left.fetch(LoanStep::KEY, {}).filter_map do |key, image|
      month = LoanMonth.parse(key)
      month unless month.image["basis"] == image["basis"] # as the step left it: restored as it was
    end
    before = months.map { |month| [ month.gap, month.held ] }
    state = snapshot
    @gap_checked += months.size if off
    yield
    if off
      months.zip(before).each do |month, (gap, held)|
        assert month.no_worse_than?(gap, held), "seed #{seed}: #{what} left #{month.key} at #{month.held} of #{month.target} (was #{gap} off, holding #{held})"
      end
    end
    true
  rescue UndoHistory::Refused => error
    @refused += 1
    assert off, "seed #{seed}: #{what} refused with nothing moved: #{error.message}"
    assert_equal UndoHistory::STALE, error.message
    assert_equal state, snapshot, "seed #{seed}: a refused #{what} changed something"
    false
  end
end
