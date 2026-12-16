require "test_helper"

# #402 How the register and schedule editors read the Payee text. All of it is
# [engineering]: text the user did not change keeps the row's payee and its
# transfer account; changed text is looked up by name.
class Issue402PayeeTextTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    travel_to Date.new(2026, 12, 16)
    @user = User.create!(email_address: "payee402@example.test", password: "password123")
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Payee plan")
    @checking = open_account("Checking", "checking", 2_000_000)
    @savings = open_account("Savings", "savings", 2_000_000)
    @card = open_account("Card", "creditCard", 0)
    @loan = open_account("Auto Loan", "autoLoan", -500_000, "interest_rate" => 5)
    @category = @plan.categories.not_deleted.where(internal: false, payment_account_id: nil).order(:id).first
  end

  teardown do
    travel_back
    Rails.cache.clear
  end

  def open_account(name, type, balance, extra = {})
    Account.open!(budget: @plan, attributes: { "name" => name, "type" => type, "balance" => balance }.merge(extra))
  end

  def add_row(payee, outflow: "50.00")
    post users_budget_account_transactions_path(@plan.public_id, @checking.public_id),
      params: { transaction: { date: Date.current.iso8601, payee: payee, category_id: "", memo: "", outflow: outflow, inflow: "" } }
  end

  def saved_row(payee)
    add_row(payee)
    assert_response :redirect
    @checking.transactions.not_deleted.order(:id).last
  end

  def ordinary_row(cleared: "uncleared")
    payee = @plan.payees.create!(name: "Payment: Auto Loan")
    writer = TransactionWriter.new(@plan)
    writer.persist_new!(writer.build("account_id" => @checking.public_id, "date" => Date.current.iso8601, "amount" => -50_000,
      "payee_id" => payee.public_id, "category_id" => @category.public_id, "cleared" => cleared))
  end

  # Opens the edit form and sends back exactly what it shows, with a new memo.
  def memo_edit(row, scope: :transaction)
    path = scope == :transaction ? [ :users_budget_account_transaction_path, row ] : [ :users_budget_account_scheduled_transaction_path, row ]
    url = send(path.first, @plan.public_id, row.account.public_id, row.public_id)
    get "#{url}/edit"
    assert_response :success
    payee = css_select("##{scope}_payee").first["value"].to_s
    select = css_select("##{scope}_category_id").first
    values = { date: css_select("##{scope}_date").first["value"], payee: payee, memo: "only the memo",
               outflow: css_select("##{scope}_outflow").first["value"].to_s, inflow: css_select("##{scope}_inflow").first["value"].to_s }
    # A disabled select is not submitted.
    values[:category_id] = select.css("option[selected]").first&.[]("value").to_s unless select["disabled"]
    values[:frequency] = row.frequency if scope == :scheduled_transaction
    params = { scope => values }
    params[:expected_date] = row.date_next.iso8601 if scope == :scheduled_transaction
    patch url, params: params
  end

  def state
    {
      transactions: @plan.transactions.order(:id).map { |t| t.attributes.except("memo", "updated_at", "knowledge") },
      schedules: @plan.scheduled_transactions.order(:id).map { |s| s.attributes.except("memo", "updated_at", "knowledge") },
      accounts: @plan.accounts.order(:id).map { |a| a.attributes.except("updated_at", "knowledge") },
      payees: @plan.payees.order(:id).pluck(:id, :name)
    }
  end

  def assert_only_memo_changes(row, scope: :transaction)
    before = state
    memo_edit(row, scope: scope)
    assert_response :redirect
    assert_nil flash[:alert]
    assert_equal "only the memo", row.reload.memo
    assert_equal before, state
  end

  # Register rows

  test "memo edit of an ordinary payee named Payment: <loan> keeps it ordinary" do
    row = ordinary_row
    assert_only_memo_changes row
    assert_nil row.transfer_account_id
    assert_equal @category.id, row.category_id
    assert_equal(-500_000, @loan.reload.balance)
  end

  test "memo edit of a reconciled ordinary payee named Payment: <loan> saves without asking" do
    assert_only_memo_changes ordinary_row(cleared: "reconciled")
  end

  test "an ordinary payee named Payment: <loan> leaves the category select enabled" do
    row = ordinary_row
    get edit_users_budget_account_transaction_path(@plan.public_id, @checking.public_id, row.public_id)
    assert_select "#transaction_category_id:not([disabled])"
    assert_select "#transaction_category_id option[selected][value=?]", @category.public_id
  end

  test "memo edit of a loan payment when two loans share a name" do
    row = saved_row("Payment: Auto Loan")
    open_account("Auto Loan", "autoLoan", -300_000)
    assert_only_memo_changes row
    assert_equal @loan.id, row.transfer_account_id
  end

  test "memo edit of a payment to the second of two loans with one name" do
    second = open_account("Second", "autoLoan", -300_000)
    row = saved_row("Payment: Second")
    second.update!(name: "Auto Loan")
    assert_only_memo_changes row
    assert_equal second.id, row.transfer_account_id
  end

  test "memo edit of a payment to a loan with spaces around its name" do
    row = saved_row("Payment: Auto Loan")
    @loan.update_columns(name: "  Auto Loan  ")
    assert_only_memo_changes row
  end

  test "memo edit of a payment to a closed loan" do
    row = saved_row("Payment: Auto Loan")
    @loan.update_columns(closed: true)
    assert_only_memo_changes row
  end

  test "memo edit of a transfer to savings when two accounts share a name" do
    row = saved_row("To/From Savings")
    open_account("Savings", "savings", 0)
    assert_only_memo_changes row
    assert_equal @savings.id, row.transfer_account_id
  end

  test "memo edit of a card payment" do
    assert_only_memo_changes saved_row("To/From Card")
  end

  test "memo edit of a card payment when two cards share a name" do
    row = saved_row("To/From Card")
    open_account("Card", "creditCard", 0)
    assert_only_memo_changes row
  end

  test "memo edit of an ordinary payee that starts with To/From" do
    row = saved_row("Grocer")
    row.payee.update_columns(name: "To/From nowhere")
    assert_only_memo_changes row
  end

  test "memo edit of an ordinary payee with spaces at its ends" do
    row = saved_row("Grocer")
    row.payee.update_columns(name: " Grocer ")
    assert_only_memo_changes row
  end

  test "linking an ordinary reconciled row asks first" do
    row = ordinary_row(cleared: "reconciled")
    patch users_budget_account_transaction_path(@plan.public_id, @checking.public_id, row.public_id),
      params: { transaction: { date: row.date.iso8601, payee: "To/From Auto Loan", category_id: @category.public_id, memo: "", outflow: "50.00", inflow: "" } }
    assert_response :unprocessable_entity
    assert_nil row.reload.transfer_account_id
  end

  test "unlinking a reconciled payment asks first" do
    row = saved_row("Payment: Auto Loan")
    row.update_columns(cleared: "reconciled")
    patch users_budget_account_transaction_path(@plan.public_id, @checking.public_id, row.public_id),
      params: { transaction: { date: row.date.iso8601, payee: "Somebody else", category_id: "", memo: "", outflow: "50.00", inflow: "" } }
    assert_response :unprocessable_entity
    assert_equal @loan.id, row.reload.transfer_account_id
  end

  test "changing the text of an ordinary row to Payment: <closed loan> is refused" do
    row = saved_row("Grocer")
    @loan.update_columns(closed: true)
    patch users_budget_account_transaction_path(@plan.public_id, @checking.public_id, row.public_id),
      params: { transaction: { date: row.date.iso8601, payee: "Payment: Auto Loan", category_id: "", memo: "", outflow: "50.00", inflow: "" } }
    assert_response :unprocessable_entity
    assert_match "There is no other open account with that name", response.body
    assert_equal "Grocer", row.reload.payee.name
  end

  # Adding

  test "adding Payment: <closed loan> is refused" do
    @loan.update_columns(closed: true)
    assert_no_difference([ "Transaction.count", "Payee.count" ]) { add_row "Payment: Auto Loan" }
    assert_response :unprocessable_entity
    assert_match "There is no other open account with that name", response.body
  end

  test "adding Payment: <name of two loans> is refused" do
    open_account("Auto Loan", "autoLoan", -300_000)
    assert_no_difference([ "Transaction.count", "Payee.count" ]) { add_row "Payment: Auto Loan" }
    assert_response :unprocessable_entity
    assert_match "More than one open account has that name", response.body
  end

  test "adding Payment: <no such loan> saves an ordinary payee" do
    row = saved_row("Payment: Boat")
    assert_nil row.transfer_account_id
    assert_equal "Payment: Boat", row.payee.name
  end

  test "adding Payment: <loan> makes the payment" do
    assert_equal @loan.id, saved_row("payment: auto loan").transfer_account_id
    assert_equal(-452_080, @loan.reload.balance)
  end

  test "adding Payment: <loan> finds a loan whose stored name has spaces at its ends" do
    @loan.update_columns(name: "  Auto Loan  ")
    assert_equal @loan.id, saved_row("Payment: Auto Loan").transfer_account_id
  end

  # Schedules

  def schedule(payee: nil, transfer: nil, category: nil)
    @plan.scheduled_transactions.create!(account: @checking, date_first: Date.current + 5, date_next: Date.current + 5, frequency: "monthly",
      amount: -50_000, payee: transfer ? transfer.transfer_payee : payee, transfer_account: transfer, category: category)
  end

  def assert_schedule_only_memo_changes(scheduled)
    assert_only_memo_changes scheduled, scope: :scheduled_transaction
  end

  test "schedule memo edit of an ordinary payee named Payment: <loan>" do
    row = schedule(payee: @plan.payees.create!(name: "Payment: Auto Loan"), category: @category)
    assert_schedule_only_memo_changes row
    assert_nil row.transfer_account_id
    assert_equal @category.id, row.category_id
  end

  test "schedule memo edit of a loan payment when two loans share a name" do
    row = schedule(transfer: @loan)
    open_account("Auto Loan", "autoLoan", -300_000)
    assert_schedule_only_memo_changes row
  end

  test "schedule memo edit of a payment to a loan with spaces around its name" do
    row = schedule(transfer: @loan)
    @loan.update_columns(name: "  Auto Loan  ")
    assert_schedule_only_memo_changes row
  end

  test "schedule memo edit of a payment to a closed loan" do
    row = schedule(transfer: @loan)
    @loan.update_columns(closed: true)
    assert_schedule_only_memo_changes row
  end

  test "schedule memo edit of a transfer to savings when two accounts share a name" do
    row = schedule(transfer: @savings)
    open_account("Savings", "savings", 0)
    assert_schedule_only_memo_changes row
  end

  test "schedule memo edit of a card payment" do
    assert_schedule_only_memo_changes schedule(transfer: @card)
  end

  test "the schedule editor shows and offers Payment: <loan>" do
    row = schedule(transfer: @loan)
    get edit_users_budget_account_scheduled_transaction_path(@plan.public_id, @checking.public_id, row.public_id)
    assert_select "#scheduled_transaction_payee[value=?]", "Payment: Auto Loan"
    assert_select "#scheduled_transaction_payee_options option[value=?]", "Payment: Auto Loan"
    assert_select "#scheduled_transaction_payee_options option[value=?]", "To/From Auto Loan", count: 0
  end

  def add_schedule(payee)
    post users_budget_account_scheduled_transactions_path(@plan.public_id, @checking.public_id),
      params: { scheduled_transaction: { date: (Date.current + 5).iso8601, frequency: "monthly", payee: payee, category_id: "", memo: "", outflow: "50.00", inflow: "" } }
  end

  test "scheduling Payment: <loan> makes a payment schedule" do
    add_schedule "Payment: Auto Loan"
    assert_response :redirect
    assert_equal @loan.id, @plan.scheduled_transactions.sole.transfer_account_id
  end

  test "scheduling Payment: <closed loan> is refused" do
    @loan.update_columns(closed: true)
    assert_no_difference([ "ScheduledTransaction.count", "Payee.count" ]) { add_schedule "Payment: Auto Loan" }
    assert_response :unprocessable_entity
    assert_match "There is no other open account with that name", response.body
  end

  test "scheduling Payment: <name of two loans> is refused" do
    open_account("Auto Loan", "autoLoan", -300_000)
    assert_no_difference([ "ScheduledTransaction.count", "Payee.count" ]) { add_schedule "Payment: Auto Loan" }
    assert_response :unprocessable_entity
    assert_match "More than one open account has that name", response.body
  end

  test "scheduling Payment: <no such loan> saves an ordinary payee" do
    add_schedule "Payment: Boat"
    assert_response :redirect
    scheduled = @plan.scheduled_transactions.sole
    assert_nil scheduled.transfer_account_id
    assert_equal "Payment: Boat", scheduled.payee.name
  end

  # Register list

  test "searching the register for payment finds a loan payment" do
    saved_row "Payment: Auto Loan"
    saved_row "Grocer"
    get users_budget_account_transactions_path(@plan.public_id, @checking.public_id, q: "payment")
    assert_select "td[data-label=Payee]", text: "Payment: Auto Loan"
    assert_select "td[data-label=Payee]", text: "Grocer", count: 0
  end

  # Only queries on accounts are counted: the register has an older per-row
  # split check that grows with the rows whatever their payee.
  test "the register's account query count does not grow with 20 transfer accounts" do
    count = lambda do
      queries = 0
      counter = ->(*, payload) { queries += 1 unless payload[:cached] || !payload[:sql].include?('FROM "accounts"') }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        get users_budget_account_transactions_path(@plan.public_id, @checking.public_id)
      end
      assert_response :success
      queries
    end
    # The accounts exist first, so only the rows differ between the two counts.
    19.times { |i| open_account("Target #{i}", i.even? ? "autoLoan" : "savings", i.even? ? -100_000 : 0) }
    saved_row "To/From Savings"
    count.call
    one = count.call
    19.times do |i|
      add_row "#{i.even? ? "Payment:" : "To/From"} Target #{i}", outflow: "1.00"
      assert_response :redirect
    end
    assert_equal 20, @checking.transactions.not_deleted.where.not(transfer_account_id: nil).distinct.count(:transfer_account_id)
    count.call
    assert_equal one, count.call
  end
end
