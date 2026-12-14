require "test_helper"

# #63 REC-04 and REC-05 warnings, with Undo of the confirmed edit and delete: saving or deleting a reconciled
# row asks first, writes nothing until confirmed, keeps typed values on Cancel,
# and keeps the row reconciled after a confirmed edit.
class ReconciledRowWarningTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Warn plan")
    @account = @budget.accounts.create!(name: "Savings", type: "savings")
    writer = TransactionWriter.new(@budget)
    @opening = add(writer, 100_000, "reconciled", "Opening")
    @pending = add(writer, -55_000, "uncleared", "Pending")
    @other = add(writer, 5_000, "cleared", "Plain")
  end

  def add(writer, amount, cleared, payee)
    writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601,
      "amount" => amount, "payee_name" => payee, "cleared" => cleared))
  end

  def balances = @account.reload.then { |a| [ a.cleared_balance, a.uncleared_balance, a.balance ] }
  def path(txn) = users_budget_account_transaction_path(@budget.public_id, @account.public_id, txn.public_id)
  def params_for(txn, inflow:, extra: {}) = { transaction: { date: Date.current.iso8601, payee: txn.payee.name, category_id: "", memo: "", outflow: "", inflow: inflow } }.merge(extra)

  test "first save of a reconciled row writes nothing and shows the warning with the typed value" do
    before = balances
    patch path(@opening), params: params_for(@opening, inflow: "101")
    assert_response :unprocessable_entity
    assert_select "h2", text: "Save Changes to Reconciled Transaction"
    assert_select "p", text: /may bring your reconciliation out of balance/
    assert_select "input[name='transaction[inflow]'][value='101']"
    assert_equal before, balances
    assert_equal "reconciled", @opening.reload.cleared
  end

  test "cancel on the warning keeps the editor and the typed value and writes nothing" do
    before = balances
    patch path(@opening), params: params_for(@opening, inflow: "101", extra: { confirm_reconciled: "0" })
    assert_response :unprocessable_entity
    assert_select "section.plan-settings__warning", count: 0
    assert_select "input[name='transaction[inflow]'][value='101']"
    assert_equal before, balances
  end

  test "confirmed save writes, recomputes balances and keeps the row reconciled" do
    patch path(@opening), params: params_for(@opening, inflow: "101", extra: { confirm_reconciled: "1" })
    assert_redirected_to users_budget_account_transactions_path(@budget.public_id, @account.public_id)
    assert_equal 101_000, @opening.reload.amount
    assert_equal "reconciled", @opening.cleared
    assert_equal [ 106_000, -55_000, 51_000 ], balances
  end

  test "invalid input on a reconciled row is rejected before any warning" do
    before = balances
    patch path(@opening), params: params_for(@opening, inflow: "1.005")
    assert_response :unprocessable_entity
    assert_select "section.plan-settings__warning", count: 0
    assert_equal before, balances
  end

  test "a row that is not reconciled saves without a warning" do
    patch path(@other), params: params_for(@other, inflow: "6")
    assert_redirected_to users_budget_account_transactions_path(@budget.public_id, @account.public_id)
    assert_equal 6_000, @other.reload.amount
  end

  test "deleting a reconciled row asks first and writes nothing" do
    before = balances
    delete path(@opening)
    assert_response :unprocessable_entity
    assert_select "h1", text: "Delete Reconciled Transaction?"
    assert_select "p", text: /will bring the reconciliation out of balance/
    assert_select "a", text: "Cancel"
    assert_equal before, balances
    assert_not @opening.reload.deleted?
  end

  test "confirmed delete removes the reconciled row and recomputes balances" do
    delete path(@opening), params: { confirm_reconciled: "1" }
    assert_redirected_to users_budget_account_transactions_path(@budget.public_id, @account.public_id)
    assert_equal [ 5_000, -55_000, -50_000 ], balances
  end

  test "deleting a row that is not reconciled keeps today's single step" do
    delete path(@other)
    assert_redirected_to users_budget_account_transactions_path(@budget.public_id, @account.public_id)
    assert_equal [ 100_000, -55_000, 45_000 ], balances
  end

  test "a memo-only edit of a reconciled row saves without the warning and stays reconciled" do
    patch path(@opening), params: { transaction: { date: Date.current.iso8601, payee: "Opening", category_id: "", memo: "note", outflow: "", inflow: "100" } }
    assert_redirected_to users_budget_account_transactions_path(@budget.public_id, @account.public_id)
    assert_equal "note", @opening.reload.memo
    assert_equal 100_000, @opening.amount
    assert_equal "reconciled", @opening.cleared
  end

  test "the same amount typed differently is still memo-only" do
    patch path(@opening), params: { transaction: { date: Date.current.iso8601, payee: "Opening", category_id: "", memo: "n2", outflow: "", inflow: "100.00" } }
    assert_redirected_to users_budget_account_transactions_path(@budget.public_id, @account.public_id)
    assert_equal "n2", @opening.reload.memo
  end

  test "only memo is exempt: a changed amount, date, payee or category still asks first" do
    group = @budget.category_groups.create!(name: "Warn group")
    category = group.categories.create!(budget: @budget, name: "Warn category")
    base = { date: Date.current.iso8601, payee: "Opening", category_id: "", memo: "", outflow: "", inflow: "100" }
    [ { inflow: "101" }, { outflow: "5", inflow: "" }, { date: (Date.current - 1).iso8601 }, { payee: "Someone else" }, { category_id: category.public_id } ].each do |change|
      before = balances
      patch path(@opening), params: { transaction: base.merge(change).merge(memo: "also a memo") }
      assert_response :unprocessable_entity, change.inspect
      assert_select "h2", text: "Save Changes to Reconciled Transaction"
      assert_equal before, balances
      assert_equal "", @opening.reload.memo.to_s, change.inspect
    end
  end

  test "the editor of a reconciled row carries the guard with the stored values for the fields that warn" do
    get edit_users_budget_account_transaction_path(@budget.public_id, @account.public_id, @opening.public_id)
    assert_select "form[data-controller~='reconcile-guard']"
    initial = JSON.parse(css_select("form[data-controller~='reconcile-guard']").first["data-reconcile-guard-initial-value"])
    assert_equal [ "transaction[category_id]", "transaction[date]", "transaction[inflow]", "transaction[outflow]", "transaction[payee]" ], initial.keys.sort
    assert_equal "100.00", initial["transaction[inflow]"]
    assert_select "button[data-reconcile-guard-save]", text: "Save"
    get edit_users_budget_account_transaction_path(@budget.public_id, @account.public_id, @other.public_id)
    assert_select "[data-controller~='reconcile-guard']", count: 0
  end

  test "the editor of a reconciled row carries the modal warning dialogs, other rows do not" do
    get edit_users_budget_account_transaction_path(@budget.public_id, @account.public_id, @opening.public_id)
    assert_select "dialog[role=alertdialog]#dlg-reconciled-save h2", text: "Save Changes to Reconciled Transaction"
    assert_select "dialog#dlg-reconciled-save button[type=submit][name=confirm_reconciled][value='1']", text: "Save"
    assert_select "dialog#dlg-reconciled-save button[data-dialog-close]", text: "Cancel"
    assert_select "dialog#dlg-reconciled-delete h2", text: "Delete Reconciled Transaction?"
    assert_select "dialog#dlg-reconciled-delete button[type=submit][name=confirm_reconciled][value='1']", text: "Delete"
    get edit_users_budget_account_transaction_path(@budget.public_id, @account.public_id, @other.public_id)
    assert_select "dialog#dlg-reconciled-save", count: 0
    assert_select "dialog#dlg-reconciled-delete", count: 0
  end

  test "another user's plan cannot reach the reconciled row, even with the confirmation" do
    stranger = PlanLifecycle.create_plan(users(:two), name: "Other user plan")
    before = balances
    patch users_budget_account_transaction_path(stranger.public_id, @account.public_id, @opening.public_id),
      params: params_for(@opening, inflow: "9", extra: { confirm_reconciled: "1" })
    assert_response :not_found
    delete users_budget_account_transaction_path(stranger.public_id, @account.public_id, @opening.public_id), params: { confirm_reconciled: "1" }
    assert_response :not_found
    assert_equal before, balances
    assert_not @opening.reload.deleted?
  end

  test "a reconciled row of my other plan is not reachable through this plan's path" do
    second = PlanLifecycle.create_plan(@user, name: "Second plan")
    second_account = second.accounts.create!(name: "Savings 2", type: "savings")
    writer = TransactionWriter.new(second)
    row = writer.persist_new!(writer.build("account_id" => second_account.public_id, "date" => Date.current.iso8601,
      "amount" => 7_000, "payee_name" => "Elsewhere", "cleared" => "reconciled"))
    patch users_budget_account_transaction_path(@budget.public_id, @account.public_id, row.public_id),
      params: params_for(row, inflow: "9", extra: { confirm_reconciled: "1" })
    assert_response :not_found
    delete users_budget_account_transaction_path(@budget.public_id, @account.public_id, row.public_id), params: { confirm_reconciled: "1" }
    assert_response :not_found
    assert_equal 7_000, row.reload.amount
    assert_not row.deleted?
  end

  TURBO = { "X-Turbo-Request-Id" => "t1" }.freeze

  test "REC-04 Undo of a confirmed edit restores the amount and balances and keeps the reconciled lock" do
    patch path(@opening), params: params_for(@opening, inflow: "101", extra: { confirm_reconciled: "1" })
    assert_equal [ 106_000, -55_000, 51_000 ], balances
    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_equal 100_000, @opening.reload.amount
    assert_equal "reconciled", @opening.cleared
    assert_equal [ 105_000, -55_000, 50_000 ], balances
    post users_budget_redo_path(@budget.public_id), headers: TURBO
    assert_equal 101_000, @opening.reload.amount
    assert_equal "reconciled", @opening.cleared
  end

  test "REC-05 Undo of a confirmed delete brings the row back reconciled with its balances" do
    delete path(@opening), params: { confirm_reconciled: "1" }
    assert_equal [ 5_000, -55_000, -50_000 ], balances
    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_not @opening.reload.deleted?
    assert_equal "reconciled", @opening.cleared
    assert_equal 100_000, @opening.amount
    assert_equal [ 105_000, -55_000, 50_000 ], balances
  end
end
