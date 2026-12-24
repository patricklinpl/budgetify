require "test_helper"

# #66 LOAN-08 (#298): the Update Balance multi-step wizard [reference,
# captured 2026-12-02 on the YNAB test plan]. Brand name substituted in the
# dialog text [engineering].
class LoanUpdateBalanceWizardTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = @user.budgets.create!(name: "Household")
    @base = "/users/budgets/#{@plan.public_id}"
    group = @plan.category_groups.create!(name: "Wants")
    @cat = group.categories.create!(budget: @plan, name: "Car Cat")
    post "#{@base}/accounts", params: { account: { name: "Car", type: "autoLoan", balance: "9750", rate: "6", payment: "300", pair: "existing", pair_category: @cat.public_id } }
    @loan = @plan.accounts.find_by!(name: "Car")
    @wizard = "#{@base}/accounts/#{@loan.public_id}/balance_update"
  end

  teardown { Rails.cache.clear }

  test "the loan header's Update Balance opens the wizard's first step [reference]" do
    get "#{@base}/accounts/#{@loan.public_id}/transactions"
    assert_includes response.body, @wizard

    get @wizard
    assert_response :success
    assert_includes response.body, "Is your current balance at your lender"
    assert_includes response.body, "-$9,750.00"
    assert_includes response.body, "No"
    assert_includes response.body, "Yes"
  end

  test "Yes posts no transaction, advances Updated, and shows the success step [reference]" do
    assert_no_difference -> { Transaction.count } do
      post @wizard, params: { step: 1, matches: "yes" }
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "Your balance has been updated! Time for the reconciliation dance."
    assert_includes response.body, "Remember to update your balance before making a payment"
    assert @loan.reload.balance_checked_at.present?

    get "#{@base}/accounts/#{@loan.public_id}/transactions"
    assert_includes response.body, "Updated today"
  end

  test "No asks for the lender balance, then shows the signed Difference [reference]" do
    post @wizard, params: { step: 1, matches: "no" }
    assert_includes response.body, "Current balance at your financial institution"

    # Entered -9,749 vs recorded -9,750: Difference +$1.00.
    post @wizard, params: { step: 2, balance: "-9749" }
    assert_response :unprocessable_entity
    assert_includes response.body, "Difference"
    assert_includes response.body, "$1.00"
    assert_includes response.body, "The balance recorded in Budgetify doesn't match your account"
    assert_includes response.body, "Keep this new interest rate going forward"
    assert_includes response.body, "checked"

    # Entered -9,751: Difference -$1.00.
    post @wizard, params: { step: 2, balance: "-9751" }
    assert_includes response.body, "-$1.00"
  end

  test "the summary lists the adjustment and the rate change, and Next commits both [reference]" do
    post @wizard, params: { step: 2, balance: "-9749" }
    post @wizard, params: { step: 3, balance: "-9749", rate: "5.5", keep: "1" }
    assert_response :unprocessable_entity
    assert_includes response.body, "we'll create a balance adjustment to get you back on track"
    assert_includes response.body, "Balance Adjustment"
    assert_includes response.body, "+$1.00"
    assert_includes response.body, "Your interest rate has been changed to 5.5% for #{Date.current.strftime("%B")} and going forward."

    assert_difference -> { Transaction.count }, +1 do
      post @wizard, params: { step: 4, balance: "-9749", rate: "5.5", keep: "1" }
    end
    assert_includes response.body, "Your balance has been updated!"

    row = @loan.transactions.not_deleted.order(:id).last
    assert_equal Account::ADJUSTMENT_PAYEE_NAME, row.payee.name
    assert_equal Account::WIZARD_ADJUSTMENT_MEMO, row.memo
    assert_equal 1_000, row.amount
    assert_equal(-9_749_000, @loan.reload.balance)
    assert_equal BigDecimal("5.5"), @loan.interest_rate
    assert @loan.balance_checked_at.present?
    assert row.balance_adjustment?
  end

  # #66 LOAN-05 [reference, update_balance/no_creates_adjustment.json]: the No
  # path leaves the loan's rows Reconciled and stamps last_reconciled_at.
  def seed_loan_activity
    @cash = @plan.accounts.create!(name: "Cash", type: "cash")
    { interest: "50", fee: "20", credit: "10" }.each do |kind, amount|
      post "#{@base}/accounts/#{@loan.public_id}/loan_activity",
        params: { activity: { kind: kind, amount: amount, date: Date.current.iso8601, request_id: SecureRandom.uuid } }
    end
    post "#{@base}/accounts/#{@loan.public_id}/loan_payment",
      params: { payment: { from_account_id: @cash.public_id, amount: "300", date: Date.current.iso8601, request_id: SecureRandom.uuid } }
    @loan.reload
  end

  test "No reconciles the cleared rows, the adjustment and the stamp together, leaving money exact [LOAN-05]" do
    seed_loan_activity
    cash_before = @cash.reload.balance
    loan_before = @loan.balance
    cat_before = @cat.reload.attributes
    ids = @loan.transactions.not_deleted.pluck(:id)
    assert_nil @loan.last_reconciled_at
    assert_equal [ "cleared" ], @loan.transactions.not_deleted.pluck(:cleared).uniq

    target = loan_before + 10_000
    steps = UndoStep.count
    post @wizard, params: { step: 4, balance: (target / 1000).to_s, rate: "6", keep: "1" }
    assert_response :unprocessable_entity
    assert_includes response.body, "Your balance has been updated!"

    @loan.reload
    adj = @loan.transactions.not_deleted.where.not(id: ids).sole
    assert_equal 10_000, adj.amount
    assert_equal Account::WIZARD_ADJUSTMENT_MEMO, adj.memo
    assert_equal target, @loan.balance
    assert_equal "reconciled", adj.cleared
    assert_equal [ "reconciled" ], @loan.transactions.not_deleted.pluck(:cleared).uniq
    assert @loan.last_reconciled_at.present?
    assert @loan.balance_checked_at.present?
    assert_equal cash_before, @cash.reload.balance
    assert_equal cat_before, @cat.reload.attributes
    assert_equal steps, UndoStep.count

    get "#{@base}/accounts/#{@loan.public_id}/transactions"
    assert_not_includes response.body, "Not Yet Reconciled"
  end

  test "a replayed or stale step 4 writes no second adjustment and reconciles nothing new [LOAN-05]" do
    seed_loan_activity
    params = { step: 4, balance: ((@loan.balance + 10_000) / 1000).to_s, rate: "6", keep: "1" }
    post @wizard, params: params
    stamp = @loan.reload.last_reconciled_at
    count = Transaction.count
    # A row recorded after the first run stays cleared on the replay.
    later = @loan.transactions.create!(budget: @plan, payee: @plan.payees.find_or_create_named!("Later"), date: Date.current,
      amount: 0, cleared: "cleared", approved: true)
    travel 1.minute do
      assert_no_difference -> { Transaction.count - 1 } do
        post @wizard, params: params
      end
    end
    assert_equal count + 1, Transaction.count
    assert_equal stamp, @loan.reload.last_reconciled_at
    assert_equal "cleared", later.reload.cleared
  end

  test "uncleared and deleted rows are not reconciled [LOAN-05]" do
    seed_loan_activity
    unc = @loan.transactions.create!(budget: @plan, payee: @plan.payees.find_or_create_named!("U"), date: Date.current,
      amount: 0, cleared: "uncleared", approved: true)
    gone = @loan.transactions.create!(budget: @plan, payee: @plan.payees.find_or_create_named!("G"), date: Date.current,
      amount: 0, cleared: "cleared", approved: true, deleted: true)
    post @wizard, params: { step: 4, balance: ((@loan.balance + 10_000) / 1000).to_s, rate: "6", keep: "1" }
    assert_equal "uncleared", unc.reload.cleared
    assert_equal "cleared", gone.reload.cleared
  end

  test "a failure after the adjustment rolls everything back [LOAN-05]" do
    seed_loan_activity
    before = @loan.transactions.pluck(:id, :cleared)
    balance = @loan.balance
    Account.class_eval { alias_method :__orig_mark, :mark_balance_checked! }
    Account.class_eval { define_method(:mark_balance_checked!) { raise ActiveRecord::StatementInvalid, "boom" } }
    begin
      assert_raises(ActiveRecord::StatementInvalid) do
        post @wizard, params: { step: 4, balance: ((balance + 10_000) / 1000).to_s, rate: "6", keep: "1" }
      end
    ensure
      Account.class_eval { alias_method :mark_balance_checked!, :__orig_mark; remove_method :__orig_mark }
    end
    @loan.reload
    assert_equal balance, @loan.balance
    assert_equal before, @loan.transactions.pluck(:id, :cleared)
    assert_nil @loan.last_reconciled_at
  end

  test "a loan closed before the wizard keeps main's behavior: adjustment posts, nothing reconciled or stamped [LOAN-05]" do
    seed_loan_activity
    post "#{@base}/accounts/#{@loan.public_id}/close"
    assert @loan.reload.closed?
    statuses = @loan.transactions.not_deleted.order(:id).pluck(:id, :cleared)
    assert_nil @loan.last_reconciled_at

    post @wizard, params: { step: 4, balance: "-500", rate: "6", keep: "1" }
    assert_includes response.body, "Your balance has been updated!"
    @loan.reload
    assert @loan.closed?
    assert_equal(-500_000, @loan.balance)
    assert_nil @loan.last_reconciled_at
    assert @loan.balance_checked_at.present?
    assert_equal statuses, @loan.transactions.not_deleted.order(:id).pluck(:id, :cleared).first(statuses.size)
    assert_equal "cleared", @loan.transactions.not_deleted.order(:id).last.cleared
  end

  test "a loan closed after the wizard opened is read as closed inside the transaction [LOAN-05]" do
    seed_loan_activity
    get @wizard
    post @wizard, params: { step: 2, balance: "-9740" }
    post @wizard, params: { step: 3, balance: "-9740", rate: "6", keep: "1" }
    post "#{@base}/accounts/#{@loan.public_id}/close"
    assert @loan.reload.closed?
    statuses = @loan.transactions.not_deleted.order(:id).pluck(:id, :cleared)

    post @wizard, params: { step: 4, balance: "-9740", rate: "6", keep: "1" }
    assert_includes response.body, "Your balance has been updated!"
    @loan.reload
    assert @loan.closed?
    assert_equal(-9_740_000, @loan.balance)
    assert_nil @loan.last_reconciled_at
    assert_equal statuses, @loan.transactions.not_deleted.order(:id).pluck(:id, :cleared).first(statuses.size)
    assert_equal [ "cleared" ], @loan.transactions.not_deleted.pluck(:cleared).uniq
  end

  test "an unchecked keep leaves the rate unchanged [unverified]" do
    post @wizard, params: { step: 4, balance: "-9749", rate: "5.5", keep: "0" }
    assert_equal(-9_749_000, @loan.reload.balance)
    assert_equal BigDecimal("6"), @loan.interest_rate
  end

  test "an equal balance writes no adjustment [engineering, unverified]" do
    assert_no_difference -> { Transaction.count } do
      post @wizard, params: { step: 4, balance: "-9750", rate: "6", keep: "1" }
    end
    assert_includes response.body, "Your balance has been updated!"
    assert @loan.reload.balance_checked_at.present?
  end

  test "a bad balance is refused at step 2" do
    post @wizard, params: { step: 2, balance: "abc" }
    assert_response :unprocessable_entity
    assert_includes response.body, "Enter the balance as a number"
  end

  test "tampered step 3 and 4 POSTs re-validate and never raise" do
    # A malformed balance at step 3 must not reach the view's BigDecimal.
    post @wizard, params: { step: 3, balance: "abc", rate: "6", keep: "1" }
    assert_response :unprocessable_entity
    assert_includes response.body, "Enter the balance as a number"

    # Step 4 commits: re-validate both fields and refuse with 422.
    assert_no_difference -> { Transaction.count } do
      post @wizard, params: { step: 4, balance: "abc", rate: "6", keep: "1" }
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "Enter the balance as a number"
    assert_equal(-9_750_000, @loan.reload.balance)

    assert_no_difference -> { Transaction.count } do
      post @wizard, params: { step: 4, balance: "-9749", rate: "lots", keep: "1" }
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "Enter the interest rate"
    assert_equal(-9_750_000, @loan.reload.balance)
    assert_equal BigDecimal("6"), @loan.interest_rate
  end

  test "the wizard still runs on a closed loan and the loan stays closed [reference]" do
    post "#{@base}/accounts/#{@loan.public_id}/close"
    assert @loan.reload.closed?
    get @wizard
    assert_response :success
    post @wizard, params: { step: 4, balance: "-9700", rate: "6", keep: "1" }
    assert_includes response.body, "Your balance has been updated!"
    assert @loan.reload.closed?
    assert_equal(-9_700_000, @loan.balance)
  end

  test "a non-loan account is refused" do
    cash = @plan.accounts.create!(name: "Cash", type: "cash")
    get "#{@base}/accounts/#{cash.public_id}/balance_update"
    assert_response :not_found
  end
end
