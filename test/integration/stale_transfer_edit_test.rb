require "test_helper"

# #60 audit (lost update): the register editor saves its whole form, so a tab
# opened before another tab changed a transfer used to put the old values back
# on both legs. The form now carries a fingerprint of the row and its other
# leg; a stale save writes nothing and says what the transfer reads now.
class StaleTransferEditTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(email_address: "stale-edit@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Stale plan")
    @savings = @budget.accounts.create!(name: "Savings", type: "savings")
    @cash = @budget.accounts.create!(name: "Cash", type: "cash")
    @checking = @budget.accounts.create!(name: "Checking", type: "checking")
    @today = Date.current
    writer = TransactionWriter.new(@budget)
    @out = writer.persist_new!(writer.build("account_id" => @savings.public_id, "date" => @today.iso8601, "amount" => -25_000,
      "transfer_account_id" => @cash.public_id, "memo" => "xfer"))
    @pair = @out.reload.transfer_transaction
  end

  def tx_path(account, transaction, action = nil)
    helper = action ? "#{action}_users_budget_account_transaction_path" : "users_budget_account_transaction_path"
    send(helper, @budget.public_id, account.public_id, transaction.public_id)
  end

  def open_editor(account, transaction)
    get tx_path(account, transaction, :edit)
    css_select("input[name=transaction_version]").first["value"]
  end

  def save(account, transaction, version, payee:, outflow: "", inflow: "", memo: "xfer")
    params = { transaction: { date: @today.iso8601, payee: payee, category_id: "", memo: memo, outflow: outflow, inflow: inflow } }
    params[:transaction_version] = version if version
    patch tx_path(account, transaction), params: params
  end

  def legs = [ @out.reload.amount, @pair.reload.amount, @savings.reload.balance, @cash.reload.balance, @checking.reload.balance ]

  test "a tab opened before another tab changed the amount cannot put the old amount back, from either leg" do
    stale_source = open_editor(@savings, @out)
    stale_counterpart = open_editor(@cash, @pair)
    fresh = open_editor(@savings, @out)
    save(@savings, @out, fresh, payee: "To/From Cash", outflow: "30")
    assert_redirected_to users_budget_account_transactions_path(@budget.public_id, @savings.public_id)
    assert_equal [ -30_000, 30_000 ], legs.first(2)
    steps = UndoStep.count if defined?(UndoStep)

    save(@savings, @out, stale_source, payee: "To/From Cash", outflow: "25", memo: "late memo")
    assert_response :unprocessable_entity
    assert_select "[role=alert]", /changed in another tab/
    assert_select "[role=alert]", /Outflow 30\.00/
    assert_select "[role=alert]", /Nothing was changed/
    assert_select "a", text: "Open the current version"
    assert_select "input#transaction_outflow[value=?]", "25"
    assert_equal [ -30_000, 30_000, -30_000, 30_000, 0 ], legs
    assert_equal "xfer", @out.reload.memo
    assert_equal "xfer", @pair.reload.memo

    save(@cash, @pair, stale_counterpart, payee: "To/From Savings", inflow: "25", memo: "late memo")
    assert_response :unprocessable_entity
    assert_select "[role=alert]", /Inflow 30\.00/
    assert_equal [ -30_000, 30_000, -30_000, 30_000, 0 ], legs
    assert_equal steps, UndoStep.count if defined?(UndoStep)
  end

  test "a stale retarget is refused: the move to another account is not undone and no leg is recreated" do
    stale = open_editor(@savings, @out)
    moved = open_editor(@savings, @out)
    save(@savings, @out, moved, payee: "To/From Checking", outflow: "25")
    live_before = Transaction.not_deleted.where(memo: "xfer").pluck(:account_id, :amount).sort

    save(@savings, @out, stale, payee: "To/From Cash", outflow: "50")
    assert_response :unprocessable_entity
    assert_select "[role=alert]", /To\/From Checking/
    assert_equal live_before, Transaction.not_deleted.where(memo: "xfer").pluck(:account_id, :amount).sort
    assert_equal [ -25_000, 0, 25_000 ], [ @savings.reload.balance, @cash.reload.balance, @checking.reload.balance ]
    other = @out.reload.transfer_transaction
    assert_equal [ @checking.id, @out.id ], [ other.account_id, other.transfer_transaction_id ]
  end

  test "saving the same values again after a successful save is reported as saved and writes nothing" do
    version = open_editor(@savings, @out)
    save(@savings, @out, version, payee: "To/From Cash", outflow: "30")
    before = legs
    updated = @out.reload.updated_at
    save(@savings, @out, version, payee: "To/From Cash", outflow: "30")
    assert_redirected_to users_budget_account_transactions_path(@budget.public_id, @savings.public_id)
    assert_equal before, legs
    assert_equal updated, @out.reload.updated_at
  end

  test "a re-saved stale form is accepted once it carries the refreshed fingerprint" do
    stale = open_editor(@savings, @out)
    save(@savings, @out, open_editor(@savings, @out), payee: "To/From Cash", outflow: "30")
    save(@savings, @out, stale, payee: "To/From Cash", outflow: "25")
    assert_response :unprocessable_entity
    refreshed = css_select("input[name=transaction_version]").first["value"]
    refute_equal stale, refreshed
    save(@savings, @out, refreshed, payee: "To/From Cash", outflow: "25")
    assert_redirected_to users_budget_account_transactions_path(@budget.public_id, @savings.public_id)
    assert_equal [ -25_000, 25_000 ], legs.first(2)
  end

  test "a validation error keeps the original fingerprint, so a later fix is still checked" do
    stale = open_editor(@savings, @out)
    save(@savings, @out, open_editor(@savings, @out), payee: "To/From Cash", outflow: "30")
    save(@savings, @out, stale, payee: "To/From Cash", outflow: "abc")
    assert_response :unprocessable_entity
    assert_select "[role=alert]", /changed in another tab/
  end

  test "a normal save, a flag change in another tab, and a form without the field all still save" do
    version = open_editor(@savings, @out)
    @out.update!(flag_color: "green")
    @pair.update!(cleared: "cleared")
    save(@savings, @out, version, payee: "To/From Cash", outflow: "40")
    assert_redirected_to users_budget_account_transactions_path(@budget.public_id, @savings.public_id)
    assert_equal [ -40_000, 40_000 ], legs.first(2)
    assert_equal "green", @out.reload.flag_color

    save(@savings, @out, nil, payee: "To/From Cash", outflow: "41")
    assert_redirected_to users_budget_account_transactions_path(@budget.public_id, @savings.public_id)
    assert_equal [ -41_000, 41_000 ], legs.first(2)
  end

  test "an ordinary row is guarded the same way and Undo still works after a normal save" do
    row = TransactionWriter.new(@budget).then { |w| w.persist_new!(w.build("account_id" => @savings.public_id, "date" => @today.iso8601, "amount" => -1_000, "payee_name" => "Shop", "memo" => "plain")) }
    stale = open_editor(@savings, row)
    save(@savings, row, open_editor(@savings, row), payee: "Shop", outflow: "2", memo: "plain")
    save(@savings, row, stale, payee: "Shop", outflow: "3", memo: "plain")
    assert_response :unprocessable_entity
    assert_equal(-2_000, row.reload.amount)
    post users_budget_undo_path(@budget.public_id)
    assert_equal(-1_000, row.reload.amount)
  end
end
