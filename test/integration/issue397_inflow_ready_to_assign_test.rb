require "test_helper"

# #397 [reference: fixtures/undocumented/transactions/add/inflow_rta.json,
# register/file_import/csv_import.json, qfx_import.json] Income can be
# categorized to "Inflow: Ready to Assign" on on-budget cash accounts.
class Issue397InflowReadyToAssignTest < ActionDispatch::IntegrationTest
  TURBO = { "X-Turbo-Request-Id" => "t" }.freeze

  setup do
    @user = User.create!(email_address: "rta397@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "RTA plan")
    @checking = Account.open!(budget: @budget, attributes: { "name" => "Checking", "type" => "checking", "balance" => 0 })
    @card = Account.open!(budget: @budget, attributes: { "name" => "Card", "type" => "creditCard", "balance" => 0 })
    @rta = @budget.categories.not_deleted.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
    @group = @budget.category_groups.create!(name: "Bills")
    @rent = @group.categories.create!(budget: @budget, name: "Rent")
  end

  def month_json
    token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    get "/v1/plans/#{@budget.public_id}/months/current", headers: { "Authorization" => "Bearer #{token}" }
    JSON.parse(response.body).dig("data", "month")
  end

  test "cash account offers inflow ready to assign first and saves inflow raising ready to assign" do
    get new_users_budget_account_transaction_path(@budget.public_id, @checking.public_id)
    assert_response :success
    body = response.body
    assert_includes body, Budget::INFLOW_CATEGORY_NAME
    # [reference] shown as an option (offered first after No category in our markup).
    assert body.index("No category") < body.index(Budget::INFLOW_CATEGORY_NAME)

    assert_difference -> { @budget.transactions.not_deleted.count }, 1 do
      post users_budget_account_transactions_path(@budget.public_id, @checking.public_id),
        params: { transaction: { date: Date.current.iso8601, payee: "Pay", category_id: @rta.public_id, memo: "", outflow: "", inflow: "50.00" } },
        headers: TURBO
    end
    assert_redirected_to users_budget_account_transactions_path(@budget.public_id, @checking.public_id)
    tx = @budget.transactions.not_deleted.order(:id).last
    assert_equal @rta.id, tx.category_id
    assert_equal 50_000, tx.amount
    # [reference] inflow to RTA raises Ready to Assign.
    assert_equal 50_000, month_json.fetch("to_be_budgeted")
  end

  test "editing and deleting the inflow adjusts ready to assign" do
    tx = TransactionWriter.new(@budget).persist_new!(TransactionWriter.new(@budget).build(
      "account_id" => @checking.public_id, "date" => Date.current.iso8601, "amount" => 50_000,
      "category_id" => @rta.public_id, "payee_name" => "Pay"
    ))
    assert_equal 50_000, month_json.fetch("to_be_budgeted")

    patch users_budget_account_transaction_path(@budget.public_id, @checking.public_id, tx.public_id),
      params: { transaction: { date: Date.current.iso8601, payee: "Pay", category_id: @rta.public_id, memo: "", outflow: "", inflow: "40.00" } },
      headers: TURBO
    assert_redirected_to users_budget_account_transactions_path(@budget.public_id, @checking.public_id)
    assert_equal 40_000, month_json.fetch("to_be_budgeted")

    delete users_budget_account_transaction_path(@budget.public_id, @checking.public_id, tx.public_id), headers: TURBO
    assert_redirected_to users_budget_account_transactions_path(@budget.public_id, @checking.public_id)
    assert_equal 0, month_json.fetch("to_be_budgeted")
  end

  test "card account does not offer ready to assign and crafted post is refused with nothing saved" do
    get new_users_budget_account_transaction_path(@budget.public_id, @card.public_id)
    assert_response :success
    refute_includes response.body, ">#{Budget::INFLOW_CATEGORY_NAME}<"

    assert_no_difference -> { @budget.transactions.not_deleted.count } do
      post users_budget_account_transactions_path(@budget.public_id, @card.public_id),
        params: { transaction: { date: Date.current.iso8601, payee: "Refund", category_id: @rta.public_id, memo: "", outflow: "", inflow: "10.00" } },
        headers: TURBO
    end
    assert_response :unprocessable_entity
    assert_includes response.body, "Choose a category from the list"
  end

  test "another plan internal category id is refused" do
    other = PlanLifecycle.create_plan(@user, name: "Other")
    other_rta = other.categories.not_deleted.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
    assert_no_difference -> { @budget.transactions.not_deleted.count } do
      post users_budget_account_transactions_path(@budget.public_id, @checking.public_id),
        params: { transaction: { date: Date.current.iso8601, payee: "Pay", category_id: other_rta.public_id, memo: "", outflow: "", inflow: "10.00" } },
        headers: TURBO
    end
    assert_response :unprocessable_entity
  end

  test "imported inflow gets ready to assign and outflow stays uncategorized, undo reverses" do
    # [reference: fixtures/undocumented/register/file_import/csv_import.json, qfx_import.json]
    csv = "Date,Payee,Memo,Outflow,Inflow\n#{Date.current.iso8601},Store,thing,5.00,\n#{Date.current.iso8601},Employer,pay,,7.00\n"
    file = Rack::Test::UploadedFile.new(StringIO.new(csv), "text/csv", original_filename: "bank.csv")
    post users_budget_account_import_preview_path(@budget.public_id, @checking.public_id), params: { file: file, date_format: "iso" }, headers: TURBO
    assert_response :success
    draft = css_select("form.import-confirm input[name=draft]").first["value"]
    digest = css_select("form.import-confirm input[name=digest]").first["value"]

    assert_difference -> { @budget.transactions.not_deleted.where(account: @checking).count }, 2 do
      post users_budget_account_import_confirm_path(@budget.public_id, @checking.public_id), params: { draft: draft, digest: digest }, headers: TURBO
    end
    outflow = @budget.transactions.not_deleted.find_by!(amount: -5000)
    inflow = @budget.transactions.not_deleted.find_by!(amount: 7000)
    assert_nil outflow.category_id
    assert_equal @rta.id, inflow.category_id
    assert_equal 7000, month_json.fetch("to_be_budgeted")

    # Undo reverses the whole import as one step. [engineering] opening balance tx from Account.open! remains.
    opening_count = @budget.transactions.not_deleted.where(account: @checking, opening_balance: true).count
    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_equal 0, month_json.fetch("to_be_budgeted")
    assert_equal opening_count, @budget.transactions.not_deleted.where(account: @checking).count
  end
end

class Issue397InflowReadyToAssignMoreTest < ActionDispatch::IntegrationTest
  TURBO = { "X-Turbo-Request-Id" => "t" }.freeze

  setup do
    @user = User.create!(email_address: "rta397b@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "RTA plan 2")
    @checking = Account.open!(budget: @budget, attributes: { "name" => "Checking", "type" => "checking", "balance" => 0 })
    @rta = @budget.categories.not_deleted.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
    @group = @budget.category_groups.create!(name: "Bills")
    @rent = @group.categories.create!(budget: @budget, name: "Rent")
  end

  def month_json
    token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    get "/v1/plans/#{@budget.public_id}/months/current", headers: { "Authorization" => "Bearer #{token}" }
    JSON.parse(response.body).dig("data", "month")
  end

  test "split can assign one line to ready to assign and one to spending category" do
    tx = TransactionWriter.new(@budget).persist_new!(TransactionWriter.new(@budget).build(
      "account_id" => @checking.public_id, "date" => Date.current.iso8601, "amount" => 100_000,
      "payee_name" => "Pay"
    ))
    # split into 60 RTA + 40 Rent (inflow split)
    patch users_budget_account_transaction_split_path(@budget.public_id, @checking.public_id, tx.public_id),
      params: { split: { outflow: "", inflow: "100.00", rows: {
        "0" => { payee: "", category_id: @rta.public_id, memo: "to assign", outflow: "", inflow: "60.00" },
        "1" => { payee: "", category_id: @rent.public_id, memo: "rent", outflow: "", inflow: "40.00" }
      } }, split_action: "save" },
      headers: TURBO
    assert_response :redirect
    tx.reload
    subs = tx.sub_transactions.not_deleted.order(:id)
    assert_equal 2, subs.size
    assert_equal [ @rta.id, @rent.id ], subs.map(&:category_id)
    assert_equal [ 60_000, 40_000 ], subs.map(&:amount)
    # RTA line increases Ready to Assign by 60.00. [reference] inflow to RTA raises RTA.
    # The 40.00 rent line is an inflow categorized to Rent (not RTA), so it does not raise RTA. [engineering/inferred]
    assert_equal 60_000, month_json.fetch("to_be_budgeted")
    # Rent category received the 40.00 as activity.
    rent_mc = @rent.month_categories.find_by(month: Date.current.beginning_of_month)
    assert_equal 40_000, rent_mc.activity
  end

  test "scheduled inflow to ready to assign can be entered now and moves ready to assign" do
    get new_users_budget_account_scheduled_transaction_path(@budget.public_id, @checking.public_id)
    assert_response :success
    assert_includes response.body, Budget::INFLOW_CATEGORY_NAME

    post users_budget_account_scheduled_transactions_path(@budget.public_id, @checking.public_id),
      params: { scheduled_transaction: { date: (Date.current + 7).iso8601, frequency: "monthly", payee: "Employer", category_id: @rta.public_id, memo: "", outflow: "", inflow: "75.00" } },
      headers: TURBO
    assert_redirected_to users_budget_account_transactions_path(@budget.public_id, @checking.public_id)
    sched = @budget.scheduled_transactions.not_deleted.last
    assert_equal @rta.id, sched.category_id

    assert_difference -> { @budget.transactions.not_deleted.count }, 1 do
      post enter_now_users_budget_account_scheduled_transaction_path(@budget.public_id, @checking.public_id, sched.public_id),
        params: { expected_date: sched.date_next.iso8601 }, headers: TURBO
    end
    posted = @budget.transactions.not_deleted.order(:id).last
    assert_equal @rta.id, posted.category_id
    assert_equal 75_000, posted.amount
    assert_equal 75_000, month_json.fetch("to_be_budgeted")
  end

  test "ready to assign is hidden from plan grid and cover overspending sources" do
    # plan grid excludes internal
    grid_json = PlanGrid.build(@budget, month: Date.current.beginning_of_month).first
    names = grid_json.flat_map { |g| g[:rows].map { |r| r[:name] } }
    refute_includes names, Budget::INFLOW_CATEGORY_NAME

    # cover overspending source categories (excludes internal/hidden/payment)
    sources = CoverOverspending.eligible(@budget)
    refute_includes sources.map(&:name), Budget::INFLOW_CATEGORY_NAME
  end
end
