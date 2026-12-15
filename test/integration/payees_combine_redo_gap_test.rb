require "test_helper"

# #65 PAYEE-03 [engineering]: Redo must refuse when a new row of ANY kind points
# at a payee Redo would delete, even a kind the source had no rows of.
class PayeesCombineRedoGapTest < ActionDispatch::IntegrationTest
  def turbo = { "X-Turbo-Request-Id" => "payees" }

  setup do
    @user = User.create!(email_address: "gap@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Gap plan")
    @cash = Account.open!(budget: @budget, attributes: { "name" => "TEST Cash", "type" => "checking", "balance" => 500_000 })
    @alpha = @budget.payees.create!(name: "TEST Alpha")
    @beta = @budget.payees.create!(name: "TEST Beta")
    w = TransactionWriter.new(@budget)
    [ @alpha, @beta ].each { |p| w.persist_new!(w.build("account_id" => @cash.public_id, "date" => Date.current.iso8601, "amount" => -1_000, "payee_id" => p.public_id, "cleared" => "uncleared")) }
  end

  test "Redo refuses when a new scheduled transaction points at a source with no scheduled rows" do
    get users_budget_payees_path(@budget.public_id)
    post combine_users_budget_payees_path(@budget.public_id), params: { payee_ids: [ @alpha.public_id, @beta.public_id ], name: "TEST Alpha" }, headers: turbo
    post users_budget_undo_path(@budget.public_id), headers: turbo
    late = @budget.scheduled_transactions.create!(account: @cash, payee: @beta, date_first: Date.current + 3, date_next: Date.current + 3, frequency: "monthly", amount: -2_000)
    post users_budget_redo_path(@budget.public_id), headers: turbo
    assert_not @beta.reload.deleted, "Redo deleted Beta although a scheduled transaction still points at it"
    assert_equal @beta.id, late.reload.payee_id
  end

  test "Redo refuses when a new payee location points at a source with no locations" do
    get users_budget_payees_path(@budget.public_id)
    post combine_users_budget_payees_path(@budget.public_id), params: { payee_ids: [ @alpha.public_id, @beta.public_id ], name: "TEST Alpha" }, headers: turbo
    post users_budget_undo_path(@budget.public_id), headers: turbo
    @beta.payee_locations.create!(latitude: "1", longitude: "2")
    post users_budget_redo_path(@budget.public_id), headers: turbo
    assert_not @beta.reload.deleted, "Redo deleted Beta although a payee location still points at it"
  end

  test "Redo refuses when a new split line points at a source with no split lines" do
    get users_budget_payees_path(@budget.public_id)
    post combine_users_budget_payees_path(@budget.public_id), params: { payee_ids: [ @alpha.public_id, @beta.public_id ], name: "TEST Alpha" }, headers: turbo
    post users_budget_undo_path(@budget.public_id), headers: turbo
    late = @budget.transactions.find_by!(payee: @alpha).sub_transactions.create!(payee: @beta, amount: -1_000)
    post users_budget_redo_path(@budget.public_id), headers: turbo
    assert_not @beta.reload.deleted, "Redo deleted Beta although a split line still points at it"
    assert_equal @beta.id, late.reload.payee_id
  end

  test "Redo refuses when a new scheduled split line points at a source with no scheduled split lines" do
    scheduled = @budget.scheduled_transactions.create!(account: @cash, date_first: Date.current + 3, date_next: Date.current + 3, frequency: "monthly", amount: -2_000)
    get users_budget_payees_path(@budget.public_id)
    post combine_users_budget_payees_path(@budget.public_id), params: { payee_ids: [ @alpha.public_id, @beta.public_id ], name: "TEST Alpha" }, headers: turbo
    post users_budget_undo_path(@budget.public_id), headers: turbo
    late = scheduled.scheduled_sub_transactions.create!(payee: @beta, amount: -2_000)
    post users_budget_redo_path(@budget.public_id), headers: turbo
    assert_not @beta.reload.deleted, "Redo deleted Beta although a scheduled split line still points at it"
    assert_equal @beta.id, late.reload.payee_id
  end
end
