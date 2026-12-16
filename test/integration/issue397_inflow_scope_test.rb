require "test_helper"

# #397 [engineering] The "Inflow: Ready to Assign" restriction lives in the
# app's forms (Account#inflow_category_option), never in the shared
# TransactionWriter, so the v1 API keeps accepting it on any account (#399).
class Issue397InflowScopeTest < ActionDispatch::IntegrationTest
  TURBO = { "X-Turbo-Request-Id" => "t" }.freeze

  setup do
    @user = User.create!(email_address: "rta397c@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Scope plan")
    open = ->(name, type) { Account.open!(budget: @budget, attributes: { "name" => name, "type" => type, "balance" => 0 }) }
    @checking = open.("Checking", "checking")
    @card = open.("Card", "creditCard")
    @loc = open.("Credit line", "lineOfCredit")
    @tracking = open.("Asset", "otherAsset")
    @rta = @budget.categories.not_deleted.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
    @token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    @auth = { "Authorization" => "Bearer #{@token}" }
  end

  def api_tx(account, **extra)
    { transaction: { account_id: account.public_id, date: Date.current.iso8601, amount: -5_000, category_id: @rta.public_id }.merge(extra) }
  end

  test "v1 API accepts the internal category on card, line of credit and split lines, on create and update" do
    [ @card, @loc ].each do |account|
      post "/v1/plans/#{@budget.public_id}/transactions", params: api_tx(account), headers: @auth, as: :json
      assert_response :created
      id = response.parsed_body.dig("data", "transaction", "id")
      assert_equal @rta.public_id, response.parsed_body.dig("data", "transaction", "category_id")

      put "/v1/plans/#{@budget.public_id}/transactions/#{id}", params: { transaction: { memo: "x", category_id: @rta.public_id } }, headers: @auth, as: :json
      assert_response :success
      assert_equal @rta.public_id, response.parsed_body.dig("data", "transaction", "category_id")
    end

    post "/v1/plans/#{@budget.public_id}/transactions",
      params: api_tx(@card, category_id: nil, subtransactions: [ { amount: -2_000, category_id: @rta.public_id }, { amount: -3_000 } ]),
      headers: @auth, as: :json
    assert_response :created
    subs = response.parsed_body.dig("data", "transaction", "subtransactions")
    assert_includes subs.map { |s| s["category_id"] }, @rta.public_id
  end

  test "crafted form posts with the internal category on a card are refused with nothing saved" do
    assert_no_difference -> { @budget.transactions.count } do
      post users_budget_account_transactions_path(@budget.public_id, @card.public_id),
        params: { transaction: { date: Date.current.iso8601, payee: "X", category_id: @rta.public_id, memo: "", outflow: "5.00", inflow: "" } }, headers: TURBO
    end
    assert_response :unprocessable_entity

    assert_no_difference -> { @budget.scheduled_transactions.count } do
      post users_budget_account_scheduled_transactions_path(@budget.public_id, @card.public_id),
        params: { scheduled_transaction: { date: (Date.current + 3).iso8601, frequency: "monthly", payee: "X", category_id: @rta.public_id, memo: "", outflow: "5.00", inflow: "" } }, headers: TURBO
    end
    assert_response :unprocessable_entity

    tx = TransactionWriter.new(@budget).persist_new!(TransactionWriter.new(@budget).build(
      "account_id" => @card.public_id, "date" => Date.current.iso8601, "amount" => -5_000, "payee_name" => "X"))
    patch users_budget_account_transaction_path(@budget.public_id, @card.public_id, tx.public_id),
      params: { transaction: { date: Date.current.iso8601, payee: "X", category_id: @rta.public_id, memo: "", outflow: "5.00", inflow: "" } }, headers: TURBO
    assert_response :unprocessable_entity
    assert_nil tx.reload.category_id

    patch users_budget_account_transaction_split_path(@budget.public_id, @card.public_id, tx.public_id),
      params: { split: { outflow: "5.00", inflow: "", rows: {
        "0" => { payee: "", category_id: @rta.public_id, memo: "", outflow: "2.00", inflow: "" },
        "1" => { payee: "", category_id: "", memo: "", outflow: "3.00", inflow: "" }
      } }, split_action: "save" }, headers: TURBO
    assert_response :unprocessable_entity
    assert_empty tx.reload.sub_transactions
  end

  test "editing a row that already has the category keeps it when another field is saved" do
    [ @card, @tracking ].each do |account|
      post "/v1/plans/#{@budget.public_id}/transactions", params: api_tx(account), headers: @auth, as: :json
      tx = @budget.transactions.find_by!(public_id: response.parsed_body.dig("data", "transaction", "id"))

      get edit_users_budget_account_transaction_path(@budget.public_id, account.public_id, tx.public_id)
      assert_select "select#transaction_category_id option[selected][value='#{@rta.public_id}']"

      patch users_budget_account_transaction_path(@budget.public_id, account.public_id, tx.public_id),
        params: { transaction: { date: tx.date.iso8601, payee: "", category_id: @rta.public_id, memo: "edited", outflow: "5.00", inflow: "" } }, headers: TURBO
      assert_response :redirect
      assert_equal "edited", tx.reload.memo
      assert_equal @rta.id, tx.category_id
    end
  end

  test "a positive card opening balance keeps the category when its memo is edited" do
    card = Account.open!(budget: @budget, attributes: { "name" => "Funded card", "type" => "creditCard", "balance" => 25_000 })
    opening = @budget.transactions.not_deleted.find_by!(account: card, opening_balance: true)
    assert_equal @rta.id, opening.category_id

    get edit_users_budget_account_transaction_path(@budget.public_id, card.public_id, opening.public_id)
    assert_response :success
    assert_select "select#transaction_category_id option[selected][value='#{@rta.public_id}']"

    patch users_budget_account_transaction_path(@budget.public_id, card.public_id, opening.public_id),
      params: { transaction: { date: opening.date.iso8601, payee: "Starting Balance", category_id: @rta.public_id, memo: "note", outflow: "", inflow: "25.00" } }, headers: TURBO
    assert_response :redirect
    assert_equal "note", opening.reload.memo
    assert_equal @rta.id, opening.category_id
  end

  test "undo then redo of an income row restores Ready to Assign" do
    month = -> {
      get "/v1/plans/#{@budget.public_id}/months/current", headers: @auth
      response.parsed_body.dig("data", "month", "to_be_budgeted")
    }
    post users_budget_account_transactions_path(@budget.public_id, @checking.public_id),
      params: { transaction: { date: Date.current.iso8601, payee: "Pay", category_id: @rta.public_id, memo: "", outflow: "", inflow: "50.00" } }, headers: TURBO
    assert_equal 50_000, month.call
    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_equal 0, month.call
    post users_budget_redo_path(@budget.public_id), headers: TURBO
    assert_equal 50_000, month.call
  end

  # [reference: register/file_import/csv_import.json] -12.50, -4.25 and +7.00 on
  # a 1,000.00 checking account: December 1,007.00, January 990.25 (#420).
  test "importing the csv fixture rows gives December 1,007.00 and January 990.25" do
    travel_to Time.zone.local(2026, 12, 15, 12) do
      budget = PlanLifecycle.create_plan(@user, name: "Import plan")
      checking = Account.open!(budget: budget, attributes: { "name" => "Import checking", "type" => "checking", "balance" => 1_000_000 })
      day = Date.current.iso8601
      csv = "Date,Payee,Memo,Outflow,Inflow\n#{day},Shop A,,12.50,\n#{day},Shop B,,4.25,\n#{day},Employer,pay,,7.00\n"
      file = Rack::Test::UploadedFile.new(StringIO.new(csv), "text/csv", original_filename: "bank.csv")
      post users_budget_account_import_preview_path(budget.public_id, checking.public_id), params: { file: file, date_format: "iso" }, headers: TURBO
      draft = css_select("form.import-confirm input[name=draft]").first["value"]
      digest = css_select("form.import-confirm input[name=digest]").first["value"]
      post users_budget_account_import_confirm_path(budget.public_id, checking.public_id), params: { draft: draft, digest: digest }, headers: TURBO

      get users_budget_path(budget.public_id)
      assert_includes css_select("body").first.text, "$1,007.00"
      get users_budget_path(budget.public_id, month: "2027-01")
      assert_includes css_select("body").first.text, "$990.25"
    end
  end
end
