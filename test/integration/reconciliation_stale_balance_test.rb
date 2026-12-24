require "test_helper"

# Reconcile confirmations are bound to the cleared balance the user was shown
# (#63 REC-06, follow-ups 1 to 4 and 6). A stale or malformed confirmation
# writes nothing: no rows, balance, adjustment, stamp or Undo step.
class ReconciliationClearedBalanceChangedTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(email_address: "stale@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Stale plan")
    @account = @budget.accounts.create!(name: "Savings", type: "savings")
    @writer = TransactionWriter.new(@budget)
    @opening = add(100_000, "cleared")
    add(-30_000, "cleared")
  end

  def add(amount, cleared)
    @writer.persist_new!(@writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601,
      "amount" => amount, "payee_name" => "Shop", "cleared" => cleared))
  end

  def path = users_budget_account_reconciliation_path(@budget.public_id, @account.public_id)
  def register = users_budget_account_transactions_path(@budget.public_id, @account.public_id)
  def stamp = @account.reload.reconciled_stamp
  def steps = UndoStep.where(budget: @budget).count
  def adjustments = @account.transactions.where(memo: Account::RECONCILIATION_MEMO).count
  def snapshot = [ @account.reload.then { |a| [ a.cleared_balance, a.uncleared_balance, a.balance, a.last_reconciled_at ] },
    @account.transactions.order(:id).pluck(:id, :cleared, :amount), adjustments, steps ]

  # Another session clears another 30 row after the page was drawn.
  def other_session_unclears
    add(30_000, "cleared")
  end

  test "both Yes surfaces and the review forms carry the displayed cleared balance" do
    get path
    assert_select "form input[name=expected_cleared][value=?]", "70000", count: 1
    get users_budget_account_transactions_path(@budget.public_id, @account.public_id)
    assert_select "#reconcile-popover input[name=expected_cleared][value=?]", "70000"
    post path, params: { answer: "no", step: "review", balance: "65", reconciled_stamp: stamp }
    assert_select "input[name=step][value=confirm_adjustment] ~ input[name=expected_cleared][value=?]", "70000"
  end

  test "a stale Yes is refused with the new balance and writes nothing" do
    shown = @account.reload.cleared_balance
    other_session_unclears
    refute_equal shown, @account.reload.cleared_balance
    before = snapshot
    post path, params: { answer: "yes", reconciled_stamp: stamp, expected_cleared: shown.to_s }
    assert_response :conflict
    assert_select ".plan-settings__errors", text: /cleared balance changed to \$100\.00 since this page was shown/
    assert_select "h2", text: /Is your account balance \$100\.00\?/
    assert_select "input[name=expected_cleared][value=?]", @account.cleared_balance.to_s
    assert_select ".field--invalid", count: 0
    assert_select "input[aria-invalid]", count: 0
    assert_equal before, snapshot
  end

  # A second change lands between the refusal and the reload. The notice, the
  # difference and the form's expected value must all use the reloaded balance.
  test "a second clear before the reload keeps notice, difference and expected value in agreement" do
    opened = { answer: "no", balance: "130", reconciled_stamp: stamp, expected_cleared: "70000" }
    add(30_000, "cleared") # first change: 100
    spec = self
    hook = Module.new do
      define_method(:reload) do |*args|
        if Thread.current[:second_clear]
          Thread.current[:second_clear] = false
          spec.add(30_000, "cleared") # second change: 130
        end
        super(*args)
      end
    end
    Account.prepend(hook)
    Thread.current[:second_clear] = true
    before_rows = @account.transactions.where(cleared: "reconciled").count
    post path, params: opened.merge(step: "finish")
    assert_response :conflict
    assert_select ".plan-settings__errors", text: /changed to \$130\.00/
    assert_select "dd", text: "$0.00" # difference 130 - 130
    assert_select "input[name=expected_cleared][value=?]", "130000"
    assert_equal before_rows, @account.transactions.where(cleared: "reconciled").count
    assert_equal 0, adjustments
    # Add a third change after the page was shown: the displayed zero difference cannot write an unseen adjustment.
    add(5_000, "cleared")
    post path, params: opened.merge(step: "finish", expected_cleared: "130000")
    assert_response :conflict
    assert_equal 0, adjustments
    assert_equal 0, @account.transactions.where(cleared: "reconciled").count
  ensure
    Thread.current[:second_clear] = false
  end

  test "a fresh confirmation after a stale Yes reconciles what was shown" do
    shown = @account.reload.cleared_balance
    other_session_unclears
    post path, params: { answer: "yes", reconciled_stamp: stamp, expected_cleared: shown.to_s }
    assert_response :conflict
    post path, params: { answer: "yes", reconciled_stamp: stamp, expected_cleared: @account.reload.cleared_balance.to_s }
    assert_redirected_to register
    assert_equal %w[reconciled], @account.transactions.where(id: @opening.id).pluck(:cleared)
    assert_equal 1, steps
  end

  test "a stale finish re-renders the new difference, writes nothing and needs a fresh Next" do
    # Confirmed: cleared 70, statement 65, difference -5.
    opened = { answer: "no", balance: "65", reconciled_stamp: stamp, expected_cleared: "70000" }
    other_session_unclears
    before = snapshot
    post path, params: opened.merge(step: "finish")
    assert_response :conflict
    assert_select ".plan-settings__errors", text: /changed to \$100\.00/
    assert_select "dd", text: "-$35.00"
    assert_select "button", text: "Next"
    assert_select "button", text: "Create Adjustment & Finish", count: 0
    assert_equal before, snapshot
  end

  test "an unchanged balance still finishes with exactly one adjustment" do
    post path, params: { answer: "no", step: "finish", balance: "65", reconciled_stamp: stamp, expected_cleared: "70000" }
    assert_redirected_to register
    assert_equal 1, adjustments
    assert_equal(-5_000, @account.transactions.find_by!(memo: Account::RECONCILIATION_MEMO).amount)
    assert_equal 1, steps
  end

  test "malformed confirmations are refused with no write" do
    before = snapshot
    [ "abc", "", "70.5", "7e4", "1" * 30, "-" ].each do |bad|
      post path, params: { answer: "yes", reconciled_stamp: stamp, expected_cleared: bad }
      assert_response :conflict
      post path, params: { answer: "no", step: "finish", balance: "65", reconciled_stamp: stamp, expected_cleared: bad }
      assert_response :conflict
    end
    assert_equal before, snapshot
  end

  test "a form without expected_cleared is not guarded, as before" do
    post path, params: { answer: "yes" }
    assert_redirected_to register
  end

  test "replaying a finished finish form writes no second adjustment or Undo step" do
    form = { answer: "no", step: "finish", balance: "65", reconciled_stamp: stamp, expected_cleared: "70000" }
    post path, params: form
    assert_redirected_to register
    after_first = snapshot
    post path, params: form
    assert_redirected_to register
    assert_match(/already reconciled/, flash[:notice])
    assert_equal after_first, snapshot
    post path, params: { answer: "yes", reconciled_stamp: form[:reconciled_stamp], expected_cleared: "70000" }
    assert_equal after_first, snapshot
  end

  test "the stale check runs after the already-reconciled check" do
    post path, params: { answer: "yes", reconciled_stamp: stamp, expected_cleared: "70000" }
    old_stamp = ""
    post path, params: { answer: "yes", reconciled_stamp: old_stamp, expected_cleared: "1" }
    assert_redirected_to register
    assert_match(/already reconciled/, flash[:notice])
  end

  test "direct callers keep the model contract" do
    assert_nothing_raised { @account.reconcile! }
    assert_raises(Account::ClearedBalanceChanged) { @account.reconcile!(expected_cleared: 1) }
  end

  test "Cancel is a link outside the Turbo-off form so it keeps Undo history" do
    post path, params: { answer: "no", step: "review", balance: "65", reconciled_stamp: stamp }
    assert_select "a.budget-back-link", text: "Cancel"
    assert_select "form a.budget-back-link", count: 0
  end

  test "amounts follow the plan currency on the page, popover and notice" do
    @budget.update!(currency_format: @budget.currency_format.as_json.merge("iso_code" => "EUR", "currency_symbol" => "€",
      "symbol_first" => false, "decimal_separator" => ",", "group_separator" => "."))
    add(1_150_000, "cleared")
    get path
    assert_select "h2", text: /Is your account balance 1\.220,00€\?/
    get register
    assert_select "#reconcile-popover strong", text: /1\.220,00€\?/
    post path, params: { answer: "no", step: "finish", balance: "1215", reconciled_stamp: stamp }
    follow_redirect!
    assert_match(/One adjustment of -5,00€/, flash[:notice].to_s)
  end
end
