require "test_helper"

# #491 [engineering]: refuse a posted replay that would put a deleted payee
# back on a live row. Combining the old payee in a different session cannot
# rewrite the stale session's snapshot. Synthetic data only.
class UndoStalePayeeTest < ActionDispatch::IntegrationTest
  TURBO = { "X-Turbo-Request-Id" => "stale-payee-replay" }.freeze
  REFUSED = "Nothing was changed: the payee was deleted after that step, so it cannot be applied safely."

  setup do
    @user = users(:one)
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Payee replay proof")
    @account = @plan.accounts.create!(name: "Checking", type: "checking")
    @category = @plan.category_groups.create!(name: "Daily").categories.create!(budget: @plan, name: "Food")
    @former = @plan.payees.create!(name: "Former Market")
    @current = @plan.payees.create!(name: "Current Market")
    @kept = @plan.payees.create!(name: "Surviving Market")
  end

  test "Undo does not restore the old payee after another session combines it" do
    row = seed_row(@former)
    get register_path
    edit_payee(row, @current)
    assert_equal @current.id, row.reload.payee_id
    combine_away(@former)

    before = ledger_and_undo
    post users_budget_undo_path(@plan.public_id), headers: TURBO
    assert_equal REFUSED, flash[:undo_status]
    assert_equal before, ledger_and_undo
    assert_equal @current.id, row.reload.payee_id
  end

  test "Redo does not restore the new payee after the edit was undone and that payee combined away" do
    row = seed_row(@current)
    get register_path
    edit_payee(row, @former)
    post users_budget_undo_path(@plan.public_id), headers: TURBO
    assert_equal "Undid the transaction edit.", flash[:undo_status]
    assert_equal @current.id, row.reload.payee_id
    combine_away(@former)

    before = ledger_and_undo
    post users_budget_redo_path(@plan.public_id), headers: TURBO
    assert_equal REFUSED, flash[:undo_status]
    assert_equal before, ledger_and_undo
    assert_equal @current.id, row.reload.payee_id
  end

  test "a deleted payee in a live split child refuses the whole bulk replay" do
    ordinary = seed_row(@current)
    writer = TransactionWriter.new(@plan)
    split = Transaction.transaction do
      writer.persist_new!(writer.build("account_id" => @account.public_id, "amount" => -20_000,
        "date" => Date.current.iso8601, "subtransactions" => [
          { "amount" => -10_000, "payee_id" => @former.public_id, "category_id" => @category.public_id },
          { "amount" => -10_000, "payee_id" => @current.public_id, "category_id" => @category.public_id }
        ]))
    end
    get register_path
    post bulk_users_budget_account_transactions_path(@plan.public_id, @account.public_id), headers: TURBO,
      params: { operation: "delete", transaction_ids: [ ordinary.public_id, split.public_id ] }
    assert ordinary.reload.deleted
    assert split.reload.deleted
    # Synthetic stale reference: unlike this fixture, Combine would stamp
    # already stored child rows and may invalidate the older snapshot sooner.
    @former.update!(deleted: true)
    before = ledger_and_undo

    post users_budget_undo_path(@plan.public_id), headers: TURBO
    assert_equal REFUSED, flash[:undo_status]
    assert_equal before, ledger_and_undo
    assert ordinary.reload.deleted
    assert split.reload.deleted
  end

  test "a deleted transfer counterpart payee refuses replay before reversing either balance" do
    other = Account.open!(budget: @plan, attributes: { "name" => "Savings", "type" => "savings", "balance" => 0 })
    source_payee = @account.transfer_payee
    writer = TransactionWriter.new(@plan)
    source = Transaction.transaction do
      writer.persist_new!(writer.build("account_id" => @account.public_id, "amount" => -10_000,
        "date" => Date.current.iso8601, "payee_id" => other.transfer_payee.public_id, "transfer_account_id" => other.public_id))
    end
    mirror = source.transfer_transaction
    assert_equal source_payee.id, mirror.payee_id
    get register_path
    delete users_budget_account_transaction_path(@plan.public_id, @account.public_id, source.public_id), headers: TURBO
    assert source.reload.deleted
    assert mirror.reload.deleted
    source_payee.update!(deleted: true)
    before = ledger_and_undo
    other_before = other.reload.attributes

    post users_budget_undo_path(@plan.public_id), headers: TURBO
    assert_equal REFUSED, flash[:undo_status]
    assert_equal before, ledger_and_undo
    assert_equal other_before, other.reload.attributes
  end

  test "a hidden payee can be restored and the later redo still applies" do
    row = seed_row(@former)
    get register_path
    edit_payee(row, @current)
    @former.update!(hidden: true)
    post users_budget_undo_path(@plan.public_id), headers: TURBO
    assert_equal "Undid the transaction edit.", flash[:undo_status]
    assert_equal @former.id, row.reload.payee_id
    post users_budget_redo_path(@plan.public_id), headers: TURBO
    assert_equal "Redid the transaction edit.", flash[:undo_status]
    assert_equal @current.id, row.reload.payee_id
    assert_equal(-10_000, @account.reload.balance)
  end

  private
    def register_path = users_budget_account_transactions_path(@plan.public_id, @account.public_id)

    def seed_row(payee)
      writer = TransactionWriter.new(@plan)
      Transaction.transaction do
        writer.persist_new!(writer.build("account_id" => @account.public_id, "amount" => -10_000,
          "date" => Date.current.iso8601, "payee_id" => payee.public_id, "category_id" => @category.public_id))
      end
    end

    def edit_payee(row, payee)
      patch users_budget_account_transaction_path(@plan.public_id, @account.public_id, row.public_id), headers: TURBO,
        params: { transaction: { date: row.date.iso8601, payee: payee.name, category_id: @category.public_id, outflow: "10", inflow: "" } }
      assert_redirected_to register_path
    end

    def combine_away(payee)
      other = open_session
      other.extend(SessionTestHelper)
      other.sign_in_as(@user)
      other.post combine_users_budget_payees_path(@plan.public_id), params: { payee_ids: [ payee.public_id, @kept.public_id ], name: @kept.name }
      assert_equal 302, other.response.status
      assert payee.reload.deleted
    end

    def ledger_and_undo
      @plan.reload
      [ @plan.server_knowledge, @account.reload.attributes, @plan.transactions.order(:id).map(&:attributes),
        SubTransaction.where(transaction_id: @plan.transactions.select(:id)).order(:id).map(&:attributes),
        @category.month_categories.order(:id).map(&:attributes), @plan.payees.order(:id).map(&:attributes),
        UndoStep.where(budget: @plan).order(:id).map(&:attributes) ]
    end
end
