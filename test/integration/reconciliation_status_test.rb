require "test_helper"

# Reconciliation status and re-reconciliation (#63 REC-06, with REC-01/REC-05).
# [reference, 2026-11-23] Savings starts cleared 100 / uncleared -55 / working
# 45 and Not Yet Reconciled. Yes reads "Reconciled a few seconds ago"; a second
# Yes at the unchanged balance adds no adjustment and is its own Undo step; one
# Undo restores the earlier reconciled time, a second restores Not Yet
# Reconciled and the cleared opening row. [engineering] a repeated or stale
# finish (double click, retry, second tab) writes nothing more.
class ReconciliationStatusTest < ActionDispatch::IntegrationTest
  TURBO = { "X-Turbo-Request-Id" => "t1" }.freeze

  setup do
    @user = User.create!(email_address: "recstat@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Rec status plan")
    @account = @budget.accounts.create!(name: "Savings", type: "savings")
    @writer = TransactionWriter.new(@budget)
    add(100_000, "cleared", payee: "Opening")
    add(-30_000, "uncleared", payee: "Distribution")
    add(-25_000, "uncleared", payee: "Groceries")
  end

  def add(amount, cleared, payee: "Shop")
    @writer.persist_new!(@writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601,
      "amount" => amount, "payee_name" => payee, "cleared" => cleared))
  end

  def balances = @account.reload.then { |a| [ a.cleared_balance, a.uncleared_balance, a.balance ] }
  def path = users_budget_account_reconciliation_path(@budget.public_id, @account.public_id)
  def register = users_budget_account_transactions_path(@budget.public_id, @account.public_id)
  def stamp = @account.reload.reconciled_stamp
  def opening = @account.transactions.find_by!(amount: 100_000)
  def undo_step = post(users_budget_undo_path(@budget.public_id), headers: TURBO)
  def redo_step = post(users_budget_redo_path(@budget.public_id), headers: TURBO)
  def adjustments = @account.transactions.not_deleted.where(memo: Account::RECONCILIATION_MEMO)

  def headline
    get register, headers: TURBO
    css_select(".reconcile-status").first.text.squish
  end

  test "a new account reads Not Yet Reconciled and the prompt asks for the cleared balance with an empty stamp" do
    get register
    assert_select ".reconcile-status", text: /Not Yet Reconciled/
    assert_select "a[href='#{path}'][data-popover-target='trigger']", text: "Reconcile"
    assert_select "#reconcile-popover .reconcile-prompt__question", text: /Is your current balance\s+\$100\.00\?/
    assert_select "#reconcile-popover summary", text: "How do I find my account balance?"
    assert_select "#reconcile-popover form input[name=answer][value=yes] ~ input[name=reconciled_stamp][value='']"
    assert_select "#reconcile-popover form[hidden] label", text: "What is your current account balance?"
  end

  test "Yes stamps the account, the headline moves with the clock and the API reports the time" do
    freeze_time do
      post path, params: { answer: "yes", reconciled_stamp: "" }
      assert_redirected_to register
      assert_equal Time.current.change(usec: Time.current.usec), @account.reload.last_reconciled_at
      assert_equal "Reconciled a few seconds ago", headline
      travel 60.seconds
      assert_equal "Reconciled a minute ago", headline
      travel 4.days
      assert_equal "Reconciled 4 days ago", headline
    end
    assert_select ".reconcile-status time[datetime='#{@account.last_reconciled_at.utc.iso8601}']"
    assert_equal [ 100_000, -55_000, 45_000 ], balances
  end

  test "a second Yes at the unchanged balance adds nothing, is its own Undo step, and Undo walks the times back" do
    first = second = nil
    freeze_time do
      post path, params: { answer: "yes", reconciled_stamp: "" }
      first = @account.reload.last_reconciled_at
      travel 2.minutes
      get register, headers: TURBO # a Turbo visit keeps the Undo history; a full reload starts a new one
      assert_select ".reconcile-prompt__question", text: /Is your current balance\s+\$100\.00\?/
      post path, params: { answer: "yes", reconciled_stamp: stamp }
      assert_equal "Reconciled.", flash[:notice]
      second = @account.reload.last_reconciled_at
      assert_operator second, :>, first
      assert_equal 0, adjustments.count
      assert_equal [ 100_000, -55_000, 45_000 ], balances
      assert_equal 2, UndoStep.where(budget: @budget).count

      undo_step
      assert_equal first, @account.reload.last_reconciled_at
      assert_equal "reconciled", opening.cleared, "the first reconciliation is kept"
      assert_equal "Reconciled 2 minutes ago", headline
      undo_step
      assert_nil @account.reload.last_reconciled_at
      assert_equal "cleared", opening.cleared
      assert_equal "Not Yet Reconciled", headline
      assert_equal [ 100_000, -55_000, 45_000 ], balances

      redo_step
      assert_equal first, @account.reload.last_reconciled_at
      redo_step
      assert_equal second, @account.reload.last_reconciled_at
      assert_equal "reconciled", opening.cleared
    end
  end

  test "a repeated Yes from the same page writes nothing more" do
    post path, params: { answer: "yes", reconciled_stamp: "" }
    first = @account.reload.last_reconciled_at
    travel 1.minute do
      post path, params: { answer: "yes", reconciled_stamp: "" }
    end
    assert_redirected_to register
    assert_equal "This account was already reconciled since that page opened. Nothing more was changed.", flash[:notice]
    assert_equal first, @account.reload.last_reconciled_at
    assert_equal 1, UndoStep.where(budget: @budget).count
  end

  test "a double-submitted Yes keeps the Undo step after following its redirect" do
    get register
    2.times { post path, params: { answer: "yes", reconciled_stamp: "" } }
    follow_redirect! # a plain document GET, like the browser after the second POST
    assert_equal 1, UndoStep.where(budget: @budget).count
    assert_select "form[action='#{users_budget_undo_path(@budget.public_id)}'] button:not([disabled])", text: "Undo"

    undo_step
    assert_nil @account.reload.last_reconciled_at
    assert_equal "cleared", opening.cleared
    assert_equal [ 100_000, -55_000, 45_000 ], balances
  end

  test "a repeated Create Adjustment & Finish records one adjustment and one step" do
    2.times { post path, params: { answer: "no", step: "finish", balance: "95", reconciled_stamp: "" } }
    assert_equal 1, adjustments.count
    assert_equal(-5_000, adjustments.first.amount)
    assert_equal [ 95_000, -55_000, 40_000 ], balances
    assert_equal 1, UndoStep.where(budget: @budget).count
  end

  test "the review page keeps the stamp it was asked with, so a reconciliation finished meanwhile stops the final step" do
    post path, params: { answer: "no", step: "review", balance: "95", reconciled_stamp: "" }
    assert_response :success
    assert_select "input[name=step][value=confirm_adjustment] ~ input[name=reconciled_stamp][value='']"
    @account.reconcile!
    reconciled_at = @account.reload.last_reconciled_at
    post path, params: { answer: "no", step: "confirm_adjustment", balance: "95", reconciled_stamp: "" }
    assert_response :success
    assert_select "input[name=step][value=finish] ~ input[name=reconciled_stamp][value='']"
    assert_equal 0, adjustments.count
    assert_equal reconciled_at, @account.reload.last_reconciled_at
    post path, params: { answer: "no", step: "finish", balance: "95", reconciled_stamp: "" }
    assert_redirected_to register
    assert_equal 0, adjustments.count
    assert_equal reconciled_at, @account.reload.last_reconciled_at
  end

  test "a form without a stamp is not guarded" do
    post path, params: { answer: "yes" }
    post path, params: { answer: "yes" }
    assert_equal "Reconciled.", flash[:notice]
    assert_equal 2, UndoStep.where(budget: @budget).count
  end

  test "Undo of a reconciliation is refused when the account was reconciled again elsewhere" do
    post path, params: { answer: "yes", reconciled_stamp: "" }
    travel 1.minute do
      @account.reload.reconcile! # another tab or session: not in this page's history
    end
    later = @account.reload.last_reconciled_at
    undo_step
    assert_equal later, @account.reload.last_reconciled_at
    assert_equal "reconciled", opening.cleared
    get register, headers: TURBO
    assert_select "p.shell-undo-status", text: /cannot be applied safely/
  end

  test "the reconciled time is guarded by plan: another user's account is a 404 and stays unstamped" do
    other = User.create!(email_address: "recstat-other@example.com", password: "password123")
    other_plan = PlanLifecycle.create_plan(other, name: "Other")
    other_account = other_plan.accounts.create!(name: "Theirs", type: "checking")
    post users_budget_account_reconciliation_path(other_plan.public_id, other_account.public_id), params: { answer: "yes", reconciled_stamp: "" }
    assert_response :not_found
    assert_nil other_account.reload.last_reconciled_at
  end

  test "the plan page register header shows the status and the prompt; a closed account has no prompt" do
    get users_budget_path(@budget.public_id, account: @account.public_id)
    assert_select ".shell-header--register .reconcile-status", text: /Not Yet Reconciled/
    assert_select ".shell-header--register #reconcile-popover"
    @account.update!(closed: true)
    get register
    assert_select "#reconcile-popover", count: 0
  end

  test "the API reports last_reconciled_at and a reconciliation and its Undo each move server knowledge" do
    token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    api = { "Authorization" => "Bearer #{token}" }
    url = "/v1/plans/#{@budget.public_id}/accounts/#{@account.public_id}"
    get url, headers: api
    assert_nil response.parsed_body.dig("data", "account", "last_reconciled_at")
    get "/v1/plans/#{@budget.public_id}/accounts", headers: api
    knowledge = response.parsed_body.dig("data", "server_knowledge")

    post path, params: { answer: "yes", reconciled_stamp: "" }
    get url, headers: api
    assert_equal @account.reload.last_reconciled_at.iso8601, response.parsed_body.dig("data", "account", "last_reconciled_at")
    get "/v1/plans/#{@budget.public_id}/accounts", params: { last_knowledge_of_server: knowledge }, headers: api
    assert_includes response.parsed_body.dig("data", "accounts").map { |a| a["id"] }, @account.public_id
    knowledge = response.parsed_body.dig("data", "server_knowledge")

    undo_step
    get "/v1/plans/#{@budget.public_id}/accounts", params: { last_knowledge_of_server: knowledge }, headers: api
    changed = response.parsed_body.dig("data", "accounts").find { |a| a["id"] == @account.public_id }
    assert changed, "the Undo is visible to a delta request"
    assert_nil changed["last_reconciled_at"]
  end
end
