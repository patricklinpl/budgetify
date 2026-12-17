require "test_helper"

# #459: the payees the app creates by a fixed name (Starting Balance, the loan
# payment, the adjustments, Escrow Held) are found by NameCheck.key, as every
# other payee lookup is, so a renamed loan or a padded copy never raises.
# Also the combine save with twins, and typed text with a NUL character.
# Synthetic data only.
class Issue459FixedPayeesTest < ActionDispatch::IntegrationTest
  TURBO = { "X-Turbo-Request-Id" => "t" }.freeze

  setup do
    Rails.cache.clear
    @user = User.create!(email_address: "fixed@example.com", password: "password123")
    sign_in_as(@user)
    @token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    @budget = PlanLifecycle.create_plan(@user, name: "Fixed plan")
    @cash = Account.open!(budget: @budget, attributes: { "name" => "Cash", "type" => "checking", "balance" => 1_000_000 })
    @group = @budget.category_groups.create!(name: "Debt")
  end

  teardown { Rails.cache.clear }

  def loan(name, type: "autoLoan")
    account = Account.open!(budget: @budget, attributes: { "name" => name, "type" => type, "balance" => -5_000_000 })
    account.update!(paired_category: @group.categories.create!(budget: @budget, name: "Pay #{name}"))
    account
  end

  def padded(name)
    payee = @budget.payees.create!(name: "placeholder #{SecureRandom.hex(4)}")
    payee.update_column(:name, name)
    payee
  end

  def api_headers = { "Authorization" => "Bearer #{@token}" }

  test "recording a payment after renaming an accented loan uses the payee of the earlier payment" do
    account = loan("PRÊT ÉTUDIANT")
    account.record_loan_payment!(from_account: @cash, amount: 100_000, date: Date.current)
    account.update!(name: "Prêt étudiant")
    assert_nothing_raised { account.record_loan_payment!(from_account: @cash, amount: 100_000, date: Date.current) }
    assert_equal 1, @budget.payees.not_deleted.where("name_key(name) = ?", NameCheck.key("Payment: Prêt étudiant")).count
  end

  test "recording a payment after CAR LOAN becomes Car Loan keeps one payee" do
    account = loan("CAR LOAN")
    account.record_loan_payment!(from_account: @cash, amount: 100_000, date: Date.current)
    account.update!(name: "Car Loan")
    assert_nothing_raised { account.record_loan_payment!(from_account: @cash, amount: 100_000, date: Date.current) }
    assert_equal 1, @budget.payees.not_deleted.where("name_key(name) = ?", NameCheck.key("Payment: Car Loan")).count
  end

  test "opening an account uses a Starting Balance payee that ends in a space" do
    existing = @cash.transactions.first.payee
    existing.update_column(:name, "Starting Balance ")
    account = Account.open!(budget: @budget, attributes: { "name" => "Savings", "type" => "savings", "balance" => 10_000 })
    assert_equal [ existing.id ], account.transactions.pluck(:payee_id)
  end

  test "adjusting a loan uses a Manual Balance Adjustment payee that ends in a space" do
    existing = padded("Manual Balance Adjustment ")
    account = loan("Truck")
    account.adjust_balance!(-4_000_000)
    assert_includes account.transactions.pluck(:payee_id), existing.id
    assert_equal 1, @budget.payees.not_deleted.where("name_key(name) = ?", NameCheck.key("Manual Balance Adjustment")).count
    assert account.transactions.joins(:payee).find_by(payee_id: existing.id).balance_adjustment?
  end

  test "reconciling uses a Reconciliation Balance Adjustment payee that ends in a space" do
    existing = padded("Reconciliation Balance Adjustment ")
    @cash.reconcile!(entered: @cash.reload.cleared_balance - 5_000)
    assert_includes @cash.transactions.pluck(:payee_id), existing.id
  end

  test "holding escrow uses an Escrow Held payee that ends in a space" do
    existing = padded("Escrow Held ")
    account = loan("Home", type: "mortgage")
    account.sync_escrow_hold!(20_000)
    assert_includes account.transactions.pluck(:payee_id), existing.id
  end

  test "the loan simulator and the adjustment editor recognise the adjustment payee in another spelling" do
    padded("manual balance adjustment ")
    account = loan("Boat")
    account.adjust_balance!(-4_000_000)
    row = account.transactions.joins(:payee).order(:id).last
    assert row.balance_adjustment?
    assert_not_equal "Updated never", Object.new.extend(LoanSimulatorHelper).loan_updated_label(account.reload)
  end

  test "a v1 create with a NUL character in the payee name answers as on main" do
    name = "a\u0000b 'q' ?"
    post "/v1/plans/#{@budget.public_id}/transactions",
      params: { transaction: { account_id: @cash.public_id, date: Date.current.iso8601, amount: -5_000, payee_name: name } },
      headers: api_headers, as: :json
    assert_response :created
    assert_equal 1, @budget.payees.where(name: name).count
  end

  test "the NUL character, quotes and a question mark in a typed name are bound, in a bulk create and the register form" do
    name = "x\u0000y \"z\" ' ?"
    post "/v1/plans/#{@budget.public_id}/transactions",
      params: { transactions: [ { account_id: @cash.public_id, date: Date.current.iso8601, amount: -5_000, payee_name: name } ] },
      headers: api_headers, as: :json
    assert_response :created
    post "/v1/plans/#{@budget.public_id}/scheduled_transactions",
      params: { scheduled_transaction: { account_id: @cash.public_id, date: (Date.current + 7).iso8601, amount: -5_000, payee_name: name } },
      headers: api_headers, as: :json
    assert_response :created
    post users_budget_account_transactions_path(@budget.public_id, @cash.public_id),
      params: { transaction: { date: Date.current.iso8601, payee: name, category_id: "", memo: "", outflow: "5.00", inflow: "" } }
    assert_response :redirect
    assert_equal 1, @budget.payees.where(name: name).count
    assert_equal 1, Payee.where(budget: @budget).named(name).count
  end

  test "combining two of three duplicates under another spelling of the name works, with Undo and Redo" do
    dups = Array.new(3) { padded("Épicerie") }
    dups[2].update_column(:name, "ÉPICERIE")
    original = @budget.payees.order(:id).pluck(:id, :name, :deleted)
    get users_budget_payees_path(@budget.public_id)
    post combine_users_budget_payees_path(@budget.public_id), params: { payee_ids: dups.first(2).map(&:public_id), name: "épicerie" }, headers: TURBO
    assert_redirected_to users_budget_payees_path(@budget.public_id)
    combined = @budget.payees.order(:id).pluck(:id, :name, :deleted)
    assert_not_equal original, combined
    assert_equal "épicerie", dups[0].reload.name
    assert dups[1].reload.deleted

    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_match(/Undid combining the payees/, flash[:undo_status])
    assert_equal original, @budget.payees.order(:id).pluck(:id, :name, :deleted)
    post users_budget_redo_path(@budget.public_id), headers: TURBO
    assert_match(/Redid combining the payees/, flash[:undo_status])
    assert_equal combined, @budget.payees.order(:id).pluck(:id, :name, :deleted)
  end
end
