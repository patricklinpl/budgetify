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

  # A row that is a transfer now: "Payment:" text must lead to a loan payment.

  NO_ACCOUNT = "There is no other open account with that name"
  SHARED = "More than one open account has that name"

  def edit_payee(row, payee, scope: :transaction)
    values = { date: (scope == :transaction ? row.date : row.date_next).iso8601, payee: payee, category_id: "", memo: "", outflow: "50.00", inflow: "" }
    if scope == :transaction
      patch users_budget_account_transaction_path(@plan.public_id, row.account.public_id, row.public_id), params: { transaction: values }
    else
      patch users_budget_account_scheduled_transaction_path(@plan.public_id, row.account.public_id, row.public_id),
        params: { scheduled_transaction: values.merge(frequency: row.frequency), expected_date: row.date_next.iso8601 }
    end
  end

  def assert_payee_refused(row, payee, message, scope: :transaction)
    before = state
    edit_payee row, payee, scope: scope
    assert_response :unprocessable_entity
    assert_match message, response.body
    assert_equal before, state
  end

  def payment_row(scope, cleared)
    return schedule(transfer: @loan) if scope == :scheduled_transaction

    saved_row("Payment: Auto Loan").tap { |row| row.update_columns(cleared: cleared) }
  end

  [ [ :transaction, "uncleared" ], [ :transaction, "reconciled" ], [ :scheduled_transaction, "scheduled" ] ].each do |scope, cleared|
    test "#{cleared} payment: a typo in the loan's name is refused" do
      assert_payee_refused payment_row(scope, cleared), "Payment: Auto Laon", NO_ACCOUNT, scope: scope
    end

    test "#{cleared} payment: a stale tab after the loan was renamed is refused" do
      row = payment_row(scope, cleared)
      @loan.update!(name: "Car")
      assert_payee_refused row, "Payment: Auto Loan", NO_ACCOUNT, scope: scope
    end

    test "#{cleared} payment: a name two loans share is refused" do
      row = payment_row(scope, cleared)
      2.times { open_account("Boat Loan", "autoLoan", -300_000) }
      assert_payee_refused row, "Payment: Boat Loan", SHARED, scope: scope
    end
  end

  test "Payment: text on a transfer in a register that cannot pay a loan is refused" do
    tracking = open_account("House", "otherAsset", 1_000_000)
    other = open_account("Car Value", "otherAsset", 1_000_000)
    writer = TransactionWriter.new(@plan)
    row = writer.persist_new!(writer.build("account_id" => tracking.public_id, "date" => Date.current.iso8601, "amount" => -50_000,
      "transfer_account_id" => other.public_id))
    assert_payee_refused row, "Payment: Auto Loan", NO_ACCOUNT
    assert_payee_refused row, "Payment: Nobody", NO_ACCOUNT
  end

  test "Payment: text on a scheduled transfer in a register that cannot pay a loan is refused" do
    tracking = open_account("House", "otherAsset", 1_000_000)
    other = open_account("Car Value", "otherAsset", 1_000_000)
    row = @plan.scheduled_transactions.create!(account: tracking, date_first: Date.current + 5, date_next: Date.current + 5,
      frequency: "monthly", amount: -50_000, payee: other.transfer_payee, transfer_account: other)
    assert_payee_refused row, "Payment: Auto Loan", NO_ACCOUNT, scope: :scheduled_transaction
  end

  [ "", "Somebody else" ].each do |text|
    test "a payment is still unlinked by the payee text #{text.inspect}" do
      row = saved_row("Payment: Auto Loan")
      edit_payee row, text
      assert_response :redirect
      assert_nil row.reload.transfer_account_id
    end

    test "a payment schedule is still unlinked by the payee text #{text.inspect}" do
      row = schedule(transfer: @loan)
      edit_payee row, text, scope: :scheduled_transaction
      assert_response :redirect
      assert_nil row.reload.transfer_account_id
    end
  end

  # New and ordinary rows on a register that cannot pay a loan.

  %w[loan tracking].product([ false, true ]).each do |kind, closed|
    test "Payment: <#{"closed " if closed}loan> is an ordinary payee on a new or ordinary row of a #{kind} register" do
      register = kind == "loan" ? @loan : open_account("House", "otherAsset", 1_000_000)
      target = open_account("Boat Loan", "autoLoan", -300_000)
      target.update_columns(closed: closed)
      post users_budget_account_transactions_path(@plan.public_id, register.public_id),
        params: { transaction: { date: Date.current.iso8601, payee: "Payment: Boat Loan", category_id: "", memo: "", outflow: "50.00", inflow: "" } }
      assert_response :redirect
      row = register.transactions.not_deleted.order(:id).last
      assert_nil row.transfer_account_id
      assert_equal "Payment: Boat Loan", row.payee.name

      row.update_columns(payee_id: @plan.payees.create!(name: "Grocer").id)
      edit_payee row, "Payment: Boat Loan"
      assert_response :redirect
      assert_nil row.reload.transfer_account_id
      assert_equal "Payment: Boat Loan", row.payee.name
    end

    test "Payment: <#{"closed " if closed}loan> is an ordinary payee on a new or ordinary schedule of a #{kind} register" do
      register = kind == "loan" ? @loan : open_account("House", "otherAsset", 1_000_000)
      target = open_account("Boat Loan", "autoLoan", -300_000)
      target.update_columns(closed: closed)
      post users_budget_account_scheduled_transactions_path(@plan.public_id, register.public_id),
        params: { scheduled_transaction: { date: (Date.current + 5).iso8601, frequency: "monthly", payee: "Payment: Boat Loan", category_id: "", memo: "", outflow: "50.00", inflow: "" } }
      assert_response :redirect
      row = @plan.scheduled_transactions.sole
      assert_nil row.transfer_account_id
      assert_equal "Payment: Boat Loan", row.payee.name

      row.update_columns(payee_id: @plan.payees.create!(name: "Grocer").id)
      edit_payee row, "Payment: Boat Loan", scope: :scheduled_transaction
      assert_response :redirect
      assert_nil row.reload.transfer_account_id
      assert_equal "Payment: Boat Loan", row.payee.name
    end
  end

  # The edit form of a kept transfer turns the Category field off.

  [ :transaction, :scheduled_transaction ].each do |scope|
    [ "closed", "deleted", "shared-name" ].each do |kind|
      test "#{scope} edit form of a payment to a #{kind} loan has the loan in its labels" do
        row = payment_row(scope, "uncleared")
        case kind
        when "closed" then @loan.update_columns(closed: true)
        when "deleted" then @loan.update_columns(deleted: true)
        else open_account("Auto Loan", "autoLoan", -300_000)
        end
        base = scope == :transaction ? "transactions" : "scheduled_transactions"
        get send("edit_users_budget_account_#{base.singularize}_path", @plan.public_id, @checking.public_id, row.public_id)
        assert_response :success
        labels = JSON.parse(css_select("[data-transfer-payee-labels-value]").first["data-transfer-payee-labels-value"])
        assert_includes labels.keys, "Payment: Auto Loan"
        assert_select "##{scope}_category_id[disabled]"
      end
    end

    test "#{scope} shared name of a kept payment is not offered to another row" do
      payment_row(scope, "uncleared")
      open_account("Auto Loan", "autoLoan", -300_000)
      other = scope == :transaction ? saved_row("Grocer") : schedule(payee: @plan.payees.create!(name: "Grocer"))
      base = scope == :transaction ? "transactions" : "scheduled_transactions"
      get send("edit_users_budget_account_#{base.singularize}_path", @plan.public_id, @checking.public_id, other.public_id)
      assert_response :success
      labels = JSON.parse(css_select("[data-transfer-payee-labels-value]").first["data-transfer-payee-labels-value"])
      refute_includes labels.keys, "Payment: Auto Loan"
      assert_select "##{scope}_payee_options option[value=?]", "Payment: Auto Loan", count: 0
    end
  end

  # The prefix needs no space, and any kind of space may follow it.

  [ :transaction, :scheduled_transaction ].each do |scope|
    [ "Payment:Auto Loan", "payment:\tAuto Loan", "Payment:\u00a0Auto Loan" ].each do |text|
      test "#{scope} payment keeps its link and amounts with the payee text #{text.inspect}" do
        row = payment_row(scope, "uncleared")
        before = state
        edit_payee row, text, scope: scope
        assert_response :redirect
        assert_nil flash[:alert]
        assert_equal @loan.id, row.reload.transfer_account_id
        assert_equal before, state
      end
    end

    [ "Payment:", "Payment:Wrong", "To/From", "To/FromWrong" ].each do |text|
      test "#{scope} payment refuses the payee text #{text.inspect}" do
        assert_payee_refused payment_row(scope, "uncleared"), text, NO_ACCOUNT, scope: scope
      end
    end
  end

  def add_with(scope, payee)
    scope == :transaction ? add_row(payee) : add_schedule(payee)
  end

  def newest(scope)
    (scope == :transaction ? @checking.transactions.not_deleted : @plan.scheduled_transactions).order(:id).last
  end

  [ :transaction, :scheduled_transaction ].each do |scope|
    test "new #{scope} with Payment:Auto Loan pays the loan" do
      add_with scope, "Payment:Auto Loan"
      assert_response :redirect
      assert_equal @loan.id, newest(scope).transfer_account_id
    end

    test "new #{scope} with To/FromSavings transfers to savings" do
      add_with scope, "To/FromSavings"
      assert_response :redirect
      assert_equal @savings.id, newest(scope).transfer_account_id
    end

    test "new #{scope} with a bare Payment: has an ordinary payee" do
      add_with scope, "Payment:"
      assert_response :redirect
      assert_nil newest(scope).transfer_account_id
      assert_equal "Payment:", newest(scope).payee.name
    end

    test "new #{scope} with a bare To/From is refused" do
      before = state
      add_with scope, "To/From"
      assert_response :unprocessable_entity
      assert_match NO_ACCOUNT, response.body
      assert_equal before, state
    end

    test "#{scope} memo edit of an ordinary payee named To/From" do
      payee = @plan.payees.create!(name: "Grocer")
      payee.update_columns(name: "To/From")
      row = if scope == :transaction
        writer = TransactionWriter.new(@plan)
        writer.persist_new!(writer.build("account_id" => @checking.public_id, "date" => Date.current.iso8601, "amount" => -50_000,
          "payee_id" => payee.public_id, "category_id" => @category.public_id))
      else
        schedule(payee: payee, category: @category)
      end
      assert_only_memo_changes row, scope: scope
      assert_nil row.transfer_account_id
      assert_equal "To/From", row.payee.name
    end
  end

  test "the label of a kept payment to a loan whose stored name ends in a space is stripped" do
    row = payment_row(:transaction, "uncleared")
    @loan.update_columns(name: "Auto Loan ")
    get edit_users_budget_account_transaction_path(@plan.public_id, @checking.public_id, row.public_id)
    assert_response :success
    labels = JSON.parse(css_select("[data-transfer-payee-labels-value]").first["data-transfer-payee-labels-value"])
    assert_includes labels.keys, "Payment: Auto Loan"
    refute_includes labels.keys, "Payment: Auto Loan "
    assert_select "#transaction_category_id[disabled]"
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
