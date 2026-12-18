require "test_helper"

# #402 A transfer to a loan holds back the estimated interest and escrow,
# however it is entered. [reference: fixtures/undocumented/transfers/add/
# checking_to_car_loan.json, loans/payoff/transfer_full_balance.json,
# transfers/delete/loan_payment2.json, loans/payment/escrow_payment.json]
# Edits, Undo, schedules and the v1 API are [inferred] or [engineering], as
# tagged on the tests.
class Issue402LoanTransferTest < ActionDispatch::IntegrationTest
  UNDO_HEADERS = { "X-Undo-Token" => "issue402" }.freeze

  setup do
    Rails.cache.clear
    travel_to Date.new(2026, 12, 16)
    @user = User.create!(email_address: "loan402@example.test", password: "password123")
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Loan plan")
    @checking = open_account("Checking", "checking", 2_000_000)
    @savings = open_account("Savings", "savings", 2_000_000)
    @card = open_account("Card", "creditCard", 0)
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

  # The invariant every scenario must keep: each loan's balance is the sum of
  # its live rows, and no live interest or escrow row lacks a live payment.
  def assert_loans_consistent
    @plan.accounts.where(type: Account::LOAN_TYPES).find_each do |loan|
      rows = loan.transactions.not_deleted
      assert_equal rows.sum(:amount), loan.balance, "#{loan.name}: balance is not the sum of its rows"
      assert_equal loan.balance, loan.cleared_balance + loan.uncleared_balance, loan.name
      assert_equal rows.where(cleared: "uncleared").sum(:amount), loan.uncleared_balance, "#{loan.name}: uncleared"
      rows.where(loan_kind: Account::LOAN_PAYMENT_SIDE_KINDS).find_each do |row|
        id = row.loan_request_id.to_s.split("##{row.loan_kind}").first
        payment = rows.where(loan_kind: nil).where.not(transfer_transaction_id: nil).find do |side|
          source = side.transfer_transaction
          source && !source.deleted && source.loan_request_id == id
        end
        assert payment, "#{loan.name}: #{row.loan_kind} row #{row.id} has no live payment"
      end
    end
  end

  def assert_balance(expected, loan = @loan)
    assert_equal expected, loan.reload.balance
    assert_loans_consistent
  end

  def money(milliunits) = format("%.2f", milliunits / 1000.0)

  def form(amount, payee, date: Date.current, memo: "", inflow: false)
    { transaction: { date: date.iso8601, payee: payee, category_id: "", memo: memo,
                     outflow: (inflow ? "" : money(amount)), inflow: (inflow ? money(amount) : "") } }
  end

  def register_pay(amount, loan: @loan, from: @checking, date: Date.current, payee: "Payment: #{loan.name}")
    post users_budget_account_transactions_path(@plan.public_id, from.public_id), params: form(amount, payee, date: date), headers: UNDO_HEADERS
    assert_response :redirect
    from.transactions.not_deleted.where.not(transfer_account_id: nil).order(:id).last
  end

  def register_edit(row, amount: row.amount.to_i.abs, payee: nil, date: row.date, memo: row.memo.to_s)
    payee ||= row.transfer_account.loan? ? "Payment: #{row.transfer_account.name}" : "To/From #{row.transfer_account.name}"
    patch users_budget_account_transaction_path(@plan.public_id, row.account.public_id, row.public_id),
      params: form(amount, payee, date: date, memo: memo), headers: UNDO_HEADERS
    assert_response :redirect
    assert_nil flash[:alert]
  end

  def register_delete(row)
    delete users_budget_account_transaction_path(@plan.public_id, row.account.public_id, row.public_id), headers: UNDO_HEADERS
    assert_response :redirect
  end

  def undo
    post users_budget_undo_path(@plan.public_id), headers: UNDO_HEADERS
    assert_no_match(/Nothing was changed|nothing to undo/, flash[:alert].to_s)
  end

  def redo_step
    post users_budget_redo_path(@plan.public_id), headers: UNDO_HEADERS
    assert_no_match(/Nothing was changed|nothing to redo/, flash[:alert].to_s)
  end

  # Runs one change, checks the loan, then checks Undo and Redo of it.
  def assert_step(before, after, loan: @loan)
    assert_balance before, loan
    yield
    assert_balance after, loan
    undo
    assert_balance before, loan
    redo_step
    assert_balance after, loan
  end

  def record_payment(amount, loan: @loan, from: @checking, request_id: SecureRandom.uuid)
    post "/users/budgets/#{@plan.public_id}/accounts/#{loan.public_id}/loan_payment",
      params: { payment: { from_account_id: from.public_id, amount: money(amount), date: Date.current.iso8601, memo: "", request_id: request_id } },
      headers: UNDO_HEADERS
    assert_response :redirect
    from.transactions.not_deleted.where.not(transfer_account_id: nil).order(:id).last
  end

  def schedule(amount, loan, date: Date.current)
    @plan.scheduled_transactions.create!(account: @checking, date_first: date, date_next: date, frequency: "monthly",
      amount: -amount, payee: loan.transfer_payee, transfer_account: loan)
  end

  def enter_now(amount, loan = @loan)
    scheduled = schedule(amount, loan, date: Date.current + 3)
    post enter_now_users_budget_account_scheduled_transaction_path(@plan.public_id, @checking.public_id, scheduled.public_id),
      params: { expected_date: scheduled.date_next.iso8601 }, headers: UNDO_HEADERS
    assert_response :redirect
  end

  def job_post(amount, loan = @loan)
    schedule(amount, loan)
    ScheduledPosting.run!
  end

  def api_attributes(amount, loan, from = @checking, date = Date.current)
    { account_id: from.public_id, date: date.iso8601, amount: -amount, payee_id: loan.transfer_payee.public_id }
  end

  def api_pay(amount, loan = @loan)
    post "/v1/plans/#{@plan.public_id}/transactions", params: { transaction: api_attributes(amount, loan) }, headers: @api, as: :json
    assert_response :created
    @plan.transactions.find_by!(public_id: response.parsed_body.dig("data", "transaction", "id"))
  end

  def api_bulk_pay(amount, loan = @loan)
    post "/v1/plans/#{@plan.public_id}/transactions", params: { transactions: [ api_attributes(amount, loan) ] }, headers: @api, as: :json
    assert_response :created
  end

  def api_update(row, attributes)
    put "/v1/plans/#{@plan.public_id}/transactions/#{row.public_id}", params: { transaction: attributes }, headers: @api, as: :json
    assert_response :ok
  end

  def api_delete(row)
    delete "/v1/plans/#{@plan.public_id}/transactions/#{row.public_id}", headers: @api
    assert_response :ok
  end

  def live_side_rows(loan = @loan)
    loan.transactions.not_deleted.where(loan_kind: Account::LOAN_PAYMENT_SIDE_KINDS)
  end

  PATHS = {
    "the register" => :register_pay,
    "Record Payment" => :record_payment,
    "Enter Now" => :enter_now,
    "the posting job" => :job_post,
    "v1 create" => :api_pay,
    "v1 bulk create" => :api_bulk_pay
  }.freeze

  def pay(method, amount, loan = @loan)
    %i[register_pay record_payment].include?(method) ? send(method, amount, loan: loan) : send(method, amount, loan)
  end

  # ---- the recorded values, through every path ----

  PATHS.each do |name, method|
    test "50.00 to a loan at -500.00 and 5% through #{name} leaves -452.08 [reference]" do
      pay(method, 50_000)
      assert_balance(-452_080)
      assert_equal [ -2_080 ], live_side_rows.pluck(:amount)
    end

    test "the full balance then the interest through #{name} leaves -2.08 then 0.00 [reference]" do
      pay(method, 500_000)
      assert_balance(-2_080)
      assert_nil @loan.reload.paid_off_at, "not paid off while the interest is owed"
      pay(method, 2_080)
      assert_balance 0
      assert_equal 1, live_side_rows.count
      assert_not_nil @loan.reload.paid_off_at
    end

    test "120.00 to a mortgage with 20.00 escrow through #{name} leaves -904.17 [reference]" do
      pay(method, 120_000, @mortgage)
      assert_balance(-904_170, @mortgage)
      assert_equal({ "escrow" => -20_000, "interest_estimated" => -4_170 }, live_side_rows(@mortgage).pluck(:loan_kind, :amount).to_h)
    end

    test "nothing is held through #{name} once the month's interest is recorded [reference]" do
      @loan.record_loan_activity!(kind: "interest", amount: 2_000, date: Date.current)
      pay(method, 50_000)
      assert_balance(-452_000)
      assert_empty live_side_rows
    end
  end

  # ---- cleared state ----

  test "the held-back rows of an uncleared payment are uncleared [reference]" do
    register_pay(500_000)
    assert_equal 497_920, @loan.reload.uncleared_balance
    assert_equal(-500_000, @loan.cleared_balance)
    assert_equal [ "uncleared" ], live_side_rows.pluck(:cleared)
  end

  test "Record Payment's rows stay cleared [engineering]" do
    record_payment(120_000, loan: @mortgage)
    assert_equal %w[cleared cleared], live_side_rows(@mortgage).pluck(:cleared)
  end

  test "changing cleared state affects the held rows only on the loan side [engineering]" do
    row = api_pay(50_000)
    loan_side = row.transfer_transaction
    ids = live_side_rows.ids
    api_update(row, { cleared: "cleared" })
    assert_equal "cleared", row.reload.cleared
    assert_equal "uncleared", loan_side.reload.cleared
    assert_equal [ "uncleared" ], live_side_rows.pluck(:cleared)
    assert_equal 47_920, @loan.reload.uncleared_balance
    assert_balance(-452_080)

    api_update(loan_side, { cleared: "cleared" })
    assert_equal [ "cleared" ], live_side_rows.pluck(:cleared)
    assert_equal ids, live_side_rows.ids
    assert_balance(-452_080)
    assert_equal 0, @loan.reload.uncleared_balance
    api_update(loan_side, { cleared: "uncleared" })
    assert_equal "cleared", row.reload.cleared
    assert_equal 47_920, @loan.reload.uncleared_balance
    assert_balance(-452_080)
  end

  # ---- Undo and Redo of each change ----

  test "Undo and Redo of a register payment [engineering]" do
    assert_step(-500_000, -452_080) { register_pay(50_000) }
  end

  test "Undo and Redo of Record Payment [engineering]" do
    assert_step(-500_000, -452_080) { record_payment(50_000) }
  end

  test "Undo and Redo of Enter Now removes and restores the rows [engineering]" do
    assert_step(-500_000, -452_080) { enter_now(50_000) }
  end

  test "Undo and Redo of an amount edit [engineering]" do
    row = register_pay(50_000)
    assert_step(-452_080, -402_080) { register_edit(row, amount: 100_000) }
    assert_equal 1, live_side_rows.count
  end

  test "Undo and Redo of an edit below the interest [engineering]" do
    row = register_pay(50_000)
    assert_step(-452_080, -500_000) { register_edit(row, amount: 1_000) }
    assert_equal [ -1_000 ], live_side_rows.pluck(:amount)
  end

  test "Undo and Redo of a date edit within the month [engineering]" do
    row = register_pay(50_000)
    assert_step(-452_080, -452_080) { register_edit(row, date: Date.new(2026, 12, 3)) }
    assert_equal [ Date.new(2026, 12, 3) ], live_side_rows.pluck(:date)
  end

  test "Undo and Redo of a date edit to another month [engineering]" do
    row = register_pay(50_000)
    assert_step(-452_080, -452_080) { register_edit(row, date: Date.new(2026, 11, 20)) }
    assert_equal [ Date.new(2026, 11, 20) ], live_side_rows.pluck(:date)
  end

  test "moving a payment into a month with recorded interest drops the estimate [engineering]" do
    @loan.record_loan_activity!(kind: "interest", amount: 2_000, date: Date.new(2026, 11, 30))
    row = register_pay(50_000)
    assert_step(-454_090, -452_000) { register_edit(row, date: Date.new(2026, 11, 20)) }
    assert_empty live_side_rows
  end

  test "Undo and Redo of moving a payment to another loan [engineering]" do
    row = register_pay(50_000)
    assert_step(-452_080, -500_000) { register_edit(row, payee: "Payment: Other Loan") }
    assert_balance(-1_155_000, @other)
    assert_equal [ -5_000 ], live_side_rows(@other).pluck(:amount)
    assert_empty live_side_rows
    undo
    assert_balance(-1_200_000, @other)
    assert_balance(-452_080)
  end

  test "Undo and Redo of moving a payment from a loan to savings [engineering]" do
    row = register_pay(50_000)
    assert_step(-452_080, -500_000) { register_edit(row, payee: "To/From Savings") }
    assert_empty live_side_rows
  end

  test "Undo and Redo of moving a transfer from savings to a loan [engineering]" do
    row = register_pay(50_000, payee: "To/From Savings")
    assert_empty live_side_rows
    assert_step(-500_000, -452_080) { register_edit(row, payee: "Payment: Auto Loan") }
  end

  test "Undo and Redo of deleting from the paying side [reference for the balance]" do
    row = register_pay(50_000)
    assert_step(-452_080, -500_000) { register_delete(row) }
  end

  test "Undo and Redo of deleting from the loan side [engineering]" do
    row = register_pay(50_000)
    mirror = row.transfer_transaction
    assert_step(-452_080, -500_000) do
      delete users_budget_account_loan_payment_path(@plan.public_id, @loan.public_id, mirror.public_id), headers: UNDO_HEADERS
      assert_response :redirect
    end
  end

  test "Undo and Redo of Edit Payment on the loan [engineering]" do
    mirror = record_payment(50_000).transfer_transaction
    assert_step(-452_080, -402_080) do
      patch users_budget_account_loan_payment_path(@plan.public_id, @loan.public_id, mirror.public_id),
        params: { payment: { amount: "100.00", date: Date.current.iso8601, memo: "", from_account_id: @savings.public_id } }, headers: UNDO_HEADERS
      assert_response :redirect
    end
    assert_equal @savings.id, mirror.reload.transfer_account_id
    assert_equal 1, live_side_rows.count
  end

  test "a payment entered in the loan's own register holds the rows [inferred]" do
    assert_step(-500_000, -452_080) do
      post users_budget_account_transactions_path(@plan.public_id, @loan.public_id), params: form(50_000, "To/From Checking", inflow: true), headers: UNDO_HEADERS
      assert_response :redirect
    end
    assert_equal 1_950_000, @checking.reload.balance
  end

  # ---- v1 update and delete ----

  test "v1 update and delete re-derive and remove the rows, from either side [inferred]" do
    row = api_pay(50_000)
    api_update(row, { amount: -100_000 })
    assert_balance(-402_080)
    api_update(row, { date: "2026-11-20" })
    assert_balance(-402_080)
    assert_equal [ Date.new(2026, 11, 20) ], live_side_rows.pluck(:date)
    api_update(row.reload.transfer_transaction, { amount: 1_000 })
    assert_balance(-500_000)
    api_update(row, { payee_id: @other.transfer_payee.public_id })
    assert_balance(-500_000)
    assert_balance(-1_200_000, @other)
    assert_empty live_side_rows
    api_update(row, { payee_id: @loan.transfer_payee.public_id, amount: -50_000 })
    assert_balance(-452_080)
    api_delete(row.reload.transfer_transaction)
    assert_balance(-500_000)

    second = api_pay(50_000)
    api_delete(second)
    assert_balance(-500_000)
  end

  test "v1 bulk update re-derives the rows [inferred]" do
    row = api_pay(50_000)
    patch "/v1/plans/#{@plan.public_id}/transactions", params: { transactions: [ { id: row.public_id, amount: -100_000 } ] }, headers: @api, as: :json
    assert_response :ok
    assert_balance(-402_080)
  end

  test "unlinking a payment into an ordinary row removes the rows [engineering]" do
    row = api_pay(50_000)
    api_update(row, { payee_id: nil, payee_name: "Cafe" })
    assert_balance(-500_000)
    assert_empty live_side_rows
  end

  # ---- older transfers, without rows ----

  def legacy_transfer
    source = @plan.transactions.create!(account: @checking, date: Date.current, amount: -50_000,
      payee: @loan.transfer_payee, transfer_account: @loan, cleared: "uncleared")
    mirror = @plan.transactions.create!(account: @loan, date: Date.current, amount: 50_000,
      payee: @checking.transfer_payee, transfer_account: @checking, transfer_transaction: source, cleared: "uncleared")
    source.update!(transfer_transaction: mirror)
    [ source, mirror ].each { |row| row.reload.apply_amounts!(+1) }
    source.reload
  end

  test "a memo-only edit of an older transfer changes no balance [engineering]" do
    row = legacy_transfer
    register_edit(row, memo: "december")
    assert_balance(-450_000)
    assert_empty live_side_rows
    api_update(row, { memo: "again", cleared: "cleared" })
    assert_balance(-450_000)
    assert_empty live_side_rows
  end

  test "an amount edit of an older transfer applies the rule once, and a second edit finds its rows [engineering]" do
    row = legacy_transfer
    register_edit(row, amount: 60_000)
    assert_balance(-442_080)
    assert_not_nil row.reload.loan_request_id
    register_edit(row, amount: 70_000)
    assert_balance(-432_080)
    assert_equal 1, live_side_rows.count
    register_delete(row)
    assert_balance(-500_000)
  end

  test "a date edit of an older transfer applies the rule [engineering]" do
    row = legacy_transfer
    assert_step(-450_000, -452_080) { register_edit(row, date: Date.new(2026, 12, 2)) }
  end

  test "an account edit of an older transfer applies the rule [engineering]" do
    row = legacy_transfer
    assert_step(-450_000, -452_080) do
      patch users_budget_account_loan_payment_path(@plan.public_id, @loan.public_id, row.transfer_transaction_id && row.transfer_transaction.public_id),
        params: { payment: { amount: "50.00", date: Date.current.iso8601, memo: "", from_account_id: @savings.public_id } }, headers: UNDO_HEADERS
      assert_response :redirect
    end
  end

  test "deleting an older transfer touches nothing else [engineering]" do
    row = legacy_transfer
    assert_step(-450_000, -500_000) { register_delete(row) }
  end

  # ---- amounts and accounts ----

  test "interest is held back once for two payments in one month [inferred]" do
    register_pay(50_000)
    api_pay(50_000)
    assert_balance(-402_080)
    assert_equal [ -2_080 ], live_side_rows.pluck(:amount)
  end

  test "escrow is held from each payment and interest once [engineering]" do
    register_pay(120_000, loan: @mortgage)
    register_pay(120_000, loan: @mortgage)
    assert_balance(-1_000_000 + 240_000 - 4_170 - 40_000, @mortgage)
  end

  test "a payment smaller than interest plus escrow holds interest first, then escrow [engineering]" do
    register_pay(10_000, loan: @mortgage)
    assert_balance(-1_000_000, @mortgage)
    assert_equal({ "escrow" => -5_830, "interest_estimated" => -4_170 }, live_side_rows(@mortgage).pluck(:loan_kind, :amount).to_h)
  end

  test "a loan at 0% holds nothing [engineering]" do
    loan = open_account("Free Loan", "autoLoan", -500_000, "interest_rate" => 0)
    register_pay(50_000, loan: loan)
    assert_balance(-450_000, loan)
    assert_empty live_side_rows(loan)
  end

  test "a closed loan accrues nothing on a new payment [engineering]" do
    @loan.close!
    api_pay(50_000)
    assert_balance 50_000
    assert_empty live_side_rows
  end

  test "a payment whose loan was closed afterwards still loses its rows when deleted [engineering]" do
    row = register_pay(50_000)
    @loan.reload.close!
    assert_balance 0
    register_delete(row)
    assert_balance(-47_920)
    assert_empty live_side_rows
  end

  test "a payment from a card holds the rows [inferred]" do
    assert_step(-500_000, -452_080) { register_pay(50_000, from: @card) }
  end

  test "a double submit of Record Payment writes one payment and one set of rows [engineering]" do
    id = SecureRandom.uuid
    2.times { record_payment(50_000, request_id: id) }
    assert_balance(-452_080)
    assert_equal 1, @checking.transactions.not_deleted.where.not(transfer_account_id: nil).count
  end

  test "a double submit of Enter Now posts one payment and one set of rows [engineering]" do
    scheduled = schedule(50_000, @loan, date: Date.current + 3)
    2.times do
      post enter_now_users_budget_account_scheduled_transaction_path(@plan.public_id, @checking.public_id, scheduled.public_id),
        params: { expected_date: (Date.current + 3).iso8601 }, headers: UNDO_HEADERS
    end
    assert_balance(-452_080)
  end

  test "a second run of the posting job adds nothing [engineering]" do
    job_post(50_000)
    ScheduledPosting.run!
    assert_balance(-452_080)
  end

  test "a schedule changes nothing before it posts, then uses the posting date's month [engineering]" do
    @loan.record_loan_activity!(kind: "interest", amount: 2_000, date: Date.current)
    schedule(50_000, @loan, date: Date.new(2027, 1, 5))
    ScheduledPosting.run!
    assert_balance(-502_000)
    travel_to Date.new(2027, 1, 5)
    ScheduledPosting.run!
    # 502.00 x 5% / 12 = 2.09: January's interest is unrecorded.
    assert_balance(-454_090)
  end

  test "a transfer out of a loan adds nothing [unverified]" do
    api_attrs = { account_id: @loan.public_id, date: Date.current.iso8601, amount: -50_000, payee_id: @checking.transfer_payee.public_id }
    post "/v1/plans/#{@plan.public_id}/transactions", params: { transaction: api_attrs }, headers: @api, as: :json
    assert_response :created
    assert_balance(-550_000)
    assert_empty live_side_rows
  end

  test "a transfer between two loans adds nothing [unverified]" do
    post "/v1/plans/#{@plan.public_id}/transactions", params: { transaction: api_attributes(50_000, @loan, @other) }, headers: @api, as: :json
    assert_response :created
    assert_balance(-450_000)
    assert_balance(-1_250_000, @other)
    assert_empty live_side_rows
  end

  test "a transfer from a tracking account adds nothing [engineering]" do
    asset = open_account("Brokerage", "otherAsset", 1_000_000)
    api_attrs = api_attributes(50_000, @loan, asset)
    post "/v1/plans/#{@plan.public_id}/transactions", params: { transaction: api_attrs }, headers: @api, as: :json
    assert_response :created
    assert_balance(-450_000)
  end

  test "a split line still cannot transfer to a loan [unverified]" do
    attrs = { account_id: @checking.public_id, date: Date.current.iso8601, amount: -50_000,
              subtransactions: [ { amount: -50_000, payee_id: @loan.transfer_payee.public_id } ] }
    post "/v1/plans/#{@plan.public_id}/transactions", params: { transaction: attrs }, headers: @api, as: :json
    assert_response :bad_request
    assert_equal TransactionWriter::SUB_TRANSFER_SCOPE, response.parsed_body.dig("error", "detail")
    assert_balance(-500_000)
  end

  test "bulk actions in the register refuse a loan payment [engineering]" do
    row = register_pay(50_000)
    %w[memo clear duplicate delete move].each do |operation|
      post bulk_users_budget_account_transactions_path(@plan.public_id, @checking.public_id),
        params: { operation: operation, transaction_ids: [ row.public_id ] }, headers: UNDO_HEADERS
      assert_match(/Nothing was changed/, flash[:alert].to_s, operation)
      assert_balance(-452_080)
    end
  end

  # ---- budget figures: the same as before the rule ----

  test "Ready to Assign and category activity count only the payment [engineering]" do
    category = @plan.category_groups.create!(name: "Debt").categories.create!(budget: @plan, name: "Car")
    @loan.update!(paired_category: category)
    month = -> do
      get "/v1/plans/#{@plan.public_id}/months/current", headers: @api
      response.parsed_body.dig("data", "month").slice("to_be_budgeted", "activity", "income")
    end
    figures = month.call
    row = register_pay(50_000)
    assert_balance(-452_080)
    assert_equal(-50_000, category.reload.month_categories.sum(:activity))
    assert_equal figures.merge("activity" => figures["activity"] - 50_000), month.call
    assert_empty live_side_rows.where.not(category_id: nil)
    register_delete(row)
    assert_equal figures, month.call
    assert_equal 0, category.reload.month_categories.sum(:activity)
  end

  # ---- wording ----

  test "the register, picker and edit form say Payment: <loan> [reference]" do
    row = register_pay(50_000)
    assert_equal "Transfer : Auto Loan", row.payee.name

    get users_budget_account_transactions_path(@plan.public_id, @checking.public_id)
    assert_select "td[data-label=Payee]", text: "Payment: Auto Loan"
    assert_select "td[data-label=Payee]", text: "Transfer : Auto Loan", count: 0

    get new_users_budget_account_transaction_path(@plan.public_id, @checking.public_id)
    assert_select "datalist#transaction_payee_options option[value='Payment: Auto Loan']", count: 1
    assert_select "datalist#transaction_payee_options option[value='To/From Auto Loan']", count: 0
    assert_select "datalist#transaction_payee_options option[value='To/From Savings']", count: 1

    get edit_users_budget_account_transaction_path(@plan.public_id, @checking.public_id, row.public_id)
    assert_select "input#transaction_payee[value='Payment: Auto Loan']"

    get "/v1/plans/#{@plan.public_id}/transactions/#{row.public_id}", headers: @api
    assert_equal "Transfer : Auto Loan", response.parsed_body.dig("data", "transaction", "payee_name")
  end

  test "Record Payment's payee is offered once in the picker [engineering]" do
    record_payment(50_000)
    get new_users_budget_account_transaction_path(@plan.public_id, @checking.public_id)
    assert_select "datalist#transaction_payee_options option[value='Payment: Auto Loan']", count: 1
  end

  test "the old To/From wording still makes the payment [engineering]" do
    register_pay(50_000, payee: "To/From Auto Loan")
    assert_balance(-452_080)
  end

  test "Payment: followed by something that is not a loan is an ordinary payee [engineering]" do
    post users_budget_account_transactions_path(@plan.public_id, @checking.public_id), params: form(50_000, "Payment: Savings"), headers: UNDO_HEADERS
    assert_response :redirect
    row = @checking.transactions.not_deleted.order(:id).last
    assert_nil row.transfer_account_id
    assert_equal "Payment: Savings", row.payee.name
  end

  test "a scheduled payment is listed as Payment: <loan> [engineering]" do
    schedule(50_000, @loan, date: Date.current + 3)
    get users_budget_account_transactions_path(@plan.public_id, @checking.public_id)
    assert_select "td[data-label=Payee]", text: "Payment: Auto Loan"
  end
end
