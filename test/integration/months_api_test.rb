require "test_helper"

# Request-level checks for the months endpoints (issue #31):
# GET /v1/plans/:plan_id/months, GET /v1/plans/:plan_id/months/:month.
class MonthsApiTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @user = User.create!(email_address: "months@example.com", password: "password123")
    @token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    @plan = @user.budgets.create!(name: "Everyday")
    @group = @plan.category_groups.create!(name: "Everyday Expenses")
  end

  teardown do
    Rails.cache.clear
  end

  test "unauthenticated requests get a 401 in the error envelope" do
    get "/v1/plans/#{@plan.public_id}/months"

    assert_response :unauthorized
    error = response.parsed_body.fetch("error")
    assert_equal "401", error.fetch("id")
    assert_equal "not_authorized", error.fetch("name")
  end

  test "unknown plans get a 404.2 in the error envelope" do
    get "/v1/plans/does-not-exist/months", headers: auth_headers

    assert_response :not_found
    error = response.parsed_body.fetch("error")
    assert_equal "404.2", error.fetch("id")
    assert_equal "resource_not_found", error.fetch("name")
  end

  test "GET months lists plan months with rollups and server_knowledge" do
    get "/v1/plans/#{@plan.public_id}/months", headers: auth_headers

    assert_response :ok
    data = response.parsed_body.fetch("data")
    assert data.key?("server_knowledge")
    months = data.fetch("months")
    current = Date.current.beginning_of_month
    listed = months.map { |m| m.fetch("month") }
    assert_equal listed.uniq, listed
    assert_includes listed, current.iso8601
    summary = months.find { |m| m.fetch("month") == current.iso8601 }
    assert_nil summary.fetch("note")
    assert_equal 0, summary.fetch("income")
    assert_equal 0, summary.fetch("budgeted")
    assert_equal 0, summary.fetch("activity")
    assert_equal 0, summary.fetch("to_be_budgeted")
    assert_equal 0.0, summary.fetch("to_be_budgeted_currency")
    assert_equal "$0.00", summary.fetch("to_be_budgeted_formatted")
    assert_nil summary.fetch("age_of_money")
    assert_equal false, summary.fetch("deleted")
  end

  test "GET months computes rollups from month assignments" do
    groceries = @group.categories.create!(budget: @plan, name: "Groceries")
    current = Date.current.beginning_of_month
    patch "/v1/plans/#{@plan.public_id}/months/#{current.iso8601}/categories/#{groceries.public_id}",
      params: { category: { budgeted: 500000 } },
      headers: auth_headers, as: :json

    get "/v1/plans/#{@plan.public_id}/months", headers: auth_headers

    assert_response :ok
    summary = response.parsed_body.fetch("data").fetch("months").find { |m| m.fetch("month") == current.iso8601 }
    assert_equal 500000, summary.fetch("budgeted")
    assert_equal 500.0, summary.fetch("budgeted_currency")
    assert_equal "$500.00", summary.fetch("budgeted_formatted")
    # Ready to Assign is income minus budgeted; no income recorded yet.
    assert_equal(-500000, summary.fetch("to_be_budgeted"))
    assert_equal(-500.0, summary.fetch("to_be_budgeted_currency"))
    assert_equal "-$500.00", summary.fetch("to_be_budgeted_formatted")
  end

  # #426. [engineering] a delta is the whole months list when anything a summary
  # depends on changed, else empty; what YNAB returns here is [unverified].
  test "GET months with last_knowledge_of_server returns every month after an assignment" do
    travel_to Time.utc(2026, 12, 16)
    @plan.update_column(:created_at, Time.utc(2026, 10, 1))
    groceries = @group.categories.create!(budget: @plan, name: "Groceries")
    knowledge = plan_knowledge
    patch "/v1/plans/#{@plan.public_id}/months/2026-12-01/categories/#{groceries.public_id}",
      params: { category: { budgeted: 100000 } },
      headers: auth_headers, as: :json

    assert_equal %w[2026-10-01 2026-11-01 2026-12-01], delta_months(knowledge).map { |m| m.fetch("month") }
  end

  test "GET months/:month returns a MonthDetail with month-specific categories" do
    @plan.update_column(:created_at, 2.months.ago)
    groceries = @group.categories.create!(budget: @plan, name: "Groceries")
    current = Date.current.beginning_of_month
    previous = current.prev_month
    patch "/v1/plans/#{@plan.public_id}/months/#{current.iso8601}/categories/#{groceries.public_id}",
      params: { category: { budgeted: 500000 } },
      headers: auth_headers, as: :json

    get "/v1/plans/#{@plan.public_id}/months/#{previous.iso8601}", headers: auth_headers

    assert_response :ok
    detail = response.parsed_body.fetch("data").fetch("month")
    assert_equal previous.iso8601, detail.fetch("month")
    categories = detail.fetch("categories")
    groceries_month = categories.find { |c| c.fetch("id") == groceries.public_id }
    assert_equal 0, groceries_month.fetch("budgeted") # amounts are specific to the requested month
    assert_includes categories.map { |c| c.fetch("name") }, "Inflow: Ready to Assign"
  end

  test "GET months/current resolves to the current month" do
    get "/v1/plans/#{@plan.public_id}/months/current", headers: auth_headers

    assert_response :ok
    detail = response.parsed_body.fetch("data").fetch("month")
    assert_equal Date.current.beginning_of_month.iso8601, detail.fetch("month")
  end

  test "GET months/:month returns a 404.2 for months before the plan's first month" do
    before_plan = @plan.created_at.to_date.beginning_of_month.prev_month
    get "/v1/plans/#{@plan.public_id}/months/#{before_plan.iso8601}", headers: auth_headers

    assert_response :not_found
    error = response.parsed_body.fetch("error")
    assert_equal "404.2", error.fetch("id")
    assert_equal "resource_not_found", error.fetch("name")
  end

  test "GET months/:month rejects future months with a 400" do
    future = Date.current.beginning_of_month.next_month
    get "/v1/plans/#{@plan.public_id}/months/#{future.iso8601}", headers: auth_headers

    assert_response :bad_request
    error = response.parsed_body.fetch("error")
    assert_equal "400", error.fetch("id")
    assert_equal "bad_request", error.fetch("name")
  end

  test "GET months/:month rejects invalid month formats with a 400" do
    get "/v1/plans/#{@plan.public_id}/months/not-a-month", headers: auth_headers

    assert_response :bad_request
    assert_equal "bad_request", response.parsed_body.fetch("error").fetch("name")
  end

  class DeltaTest < ActionDispatch::IntegrationTest
    TURBO = { "X-Turbo-Request-Id" => "t1" }.freeze

    setup do
      Rails.cache.clear
      travel_to Time.utc(2026, 12, 16)
      @user = User.create!(email_address: "months-delta@example.com", password: "password123")
      @token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
      sign_in_as(@user)
      @plan = PlanLifecycle.create_plan(@user, name: "Delta plan")
      # The first month stays August, so no write below changes which months are listed.
      @plan.update_column(:created_at, Time.utc(2026, 8, 1))
      @checking = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 0 })
      @savings = Account.open!(budget: @plan, attributes: { "name" => "Savings", "type" => "savings", "balance" => 0 })
      @card = Account.open!(budget: @plan, attributes: { "name" => "Card", "type" => "creditCard", "balance" => 0 })
      group = @plan.category_groups.create!(name: "Needs")
      @groceries = group.categories.create!(budget: @plan, name: "Groceries")
      @fun = group.categories.create!(budget: @plan, name: "Fun")
      @writer = TransactionWriter.new(@plan)
    end

    teardown { Rails.cache.clear }

    test "the issue's example: an uncategorized December row also returns January" do
      travel_to Time.utc(2027, 1, 16)
      before, knowledge = snapshot
      add(amount: -10_000, date: "2026-12-10", category: nil)
      delta = delta_months(knowledge)
      january = delta.find { |m| m["month"] == "2027-01-01" }
      assert_equal before.find { |m| m["month"] == "2027-01-01" }["to_be_budgeted"] - 10_000, january["to_be_budgeted"]
      assert_equal full_months, apply(before, delta)
    end

    test "no change gives an empty list" do
      assert_equal [], delta_months(plan_knowledge)
    end

    test "a request without the parameter is the full list" do
      assert_equal %w[2026-08-01 2026-09-01 2026-10-01 2026-11-01 2026-12-01], full_months.map { |m| m["month"] }
    end

    test "adding a categorized row" do
      assert_delta { add(amount: -10_000, date: "2026-10-05") }
    end

    test "adding an uncategorized row" do
      assert_delta { add(amount: -10_000, date: "2026-10-05", category: nil) }
    end

    test "editing a row" do
      row = add(amount: -10_000, date: "2026-10-05")
      assert_delta { update_row(row, "amount" => -25_000) }
    end

    test "deleting a categorized row" do
      row = add(amount: -10_000, date: "2026-10-05")
      assert_delta { @writer.destroy!(row) }
    end

    test "deleting an uncategorized row" do
      row = add(amount: -10_000, date: "2026-10-05", category: nil)
      assert_delta { @writer.destroy!(row) }
    end

    test "moving a categorized row to a later month" do
      row = add(amount: -10_000, date: "2026-09-05")
      assert_delta { update_row(row, "date" => "2026-11-05") }
    end

    test "moving an uncategorized row to a later month" do
      row = add(amount: -10_000, date: "2026-09-05", category: nil)
      assert_delta { update_row(row, "date" => "2026-11-05") }
    end

    test "moving an uncategorized row to an earlier month" do
      row = add(amount: -10_000, date: "2026-11-05", category: nil)
      assert_delta { update_row(row, "date" => "2026-09-05") }
    end

    test "a row that leaves the first month shortens the list and the delta is that list" do
      @plan.update_column(:created_at, Time.utc(2026, 12, 1))
      # Uncategorized, so no month amount is left behind in September.
      row = add(amount: -10_000, date: "2026-09-05", category: nil)
      before, knowledge = snapshot
      assert_includes before.map { |m| m["month"] }, "2026-09-01"
      update_row(row, "date" => "2026-11-05")
      assert_not_includes full_months.map { |m| m["month"] }, "2026-09-01"
      assert_equal full_months, delta_months(knowledge)
    end

    test "adding a split" do
      assert_delta { add_split(date: "2026-10-05") }
    end

    test "editing split lines" do
      row = add_split(date: "2026-10-05")
      assert_delta do
        # v1 cannot update an existing split's lines (#457), so the web editor's path.
        @writer.update!(row, { "amount" => -10_000, "subtransactions" => [ { "amount" => -1_000, "category_id" => @groceries.public_id }, { "amount" => -9_000 } ] }, rebuild_subs: true)
      end
    end

    test "a split line write on its own" do
      row = add_split(date: "2026-10-05")
      knowledge = plan_knowledge
      row.sub_transactions.first.update!(memo: "line only")
      assert_equal full_months, delta_months(knowledge)
    end

    test "deleting a split" do
      row = add_split(date: "2026-10-05")
      assert_delta { @writer.destroy!(row) }
    end

    test "a card row" do
      assert_delta { add(amount: -10_000, date: "2026-10-05", account: @card) }
    end

    test "a transfer from a card to checking" do
      assert_delta { add(amount: -30_000, date: "2026-10-05", account: @card, category: nil, extra: { "transfer_account_id" => @checking.public_id }) }
    end

    test "a transfer between cash accounts, then deleted" do
      row = nil
      assert_delta { row = add(amount: -30_000, date: "2026-10-05", category: nil, extra: { "transfer_account_id" => @savings.public_id }) }
      assert_delta { @writer.destroy!(row) }
    end

    test "assigning money" do
      assert_delta { assign(@groceries, "2026-10-01", 100_000) }
    end

    test "moving money between categories" do
      assign(@fun, "2026-12-01", 100_000)
      add(amount: -20_000, date: "2026-12-05")
      assert_delta do
        post cover_confirm_users_budget_category_path(@plan.public_id, @groceries.public_id), params: { source_id: @fun.public_id, expected_deficit: 20_000 }
        assert_response :redirect
      end
    end

    test "hiding a category" do
      assert_delta do
        patch users_budget_category_path(@plan.public_id, @groceries.public_id), params: { category: { name: "Groceries", hidden: "true" } }
        assert @groceries.reload.hidden
      end
    end

    test "deleting a category with a replacement" do
      add(amount: -10_000, date: "2026-10-05")
      assign(@groceries, "2026-10-01", 4_000)
      assert_delta { CategoryRemoval.delete_category!(@groceries, replacement: @fun) }
    end

    test "deleting a category and returning its assigned amount" do
      # No money movement: a movement counts as history and would need a replacement.
      @groceries.month_categories.create!(month: Date.new(2026, 10, 1), budgeted: 4_000)
      assert_delta { CategoryRemoval.delete_category!(@groceries, return_assigned: true) }
    end

    test "closing an account with an adjustment" do
      add(amount: 80_000, date: "2026-10-05", category: nil, account: @savings)
      assert_delta { @savings.reload.close! }
      assert_equal 0, @savings.reload.balance
    end

    test "writing a month note" do
      assert_delta { note("2026-10", "October note") }
    end

    test "removing a month note" do
      note("2026-10", "October note")
      assert_delta { note("2026-10", "") }
    end

    test "saving a month note unchanged gives an empty list" do
      note("2026-10", "October note")
      knowledge = plan_knowledge
      note("2026-10", "October note")
      note("2026-09", "")
      assert_equal [], delta_months(knowledge)
    end

    test "changing the currency format" do
      assert_delta do
        patch "/v1/plans/#{@plan.public_id}/settings", params: { settings: { currency_format: { iso_code: "EUR", currency_symbol: "€" } } }, headers: auth_headers, as: :json
        assert_response :ok
      end
    end

    test "Undo and Redo of an added row" do
      register = users_budget_account_transactions_path(@plan.public_id, @checking.public_id)
      get register
      post register, params: { transaction: { date: "2026-12-10", payee: "Shop", category_id: "", memo: "undo me", outflow: "10", inflow: "" } }, headers: TURBO
      row = @plan.transactions.find_by!(memo: "undo me")
      assert_delta { post users_budget_undo_path(@plan.public_id), headers: TURBO }
      assert row.reload.deleted
      assert_delta { post users_budget_redo_path(@plan.public_id), headers: TURBO }
      assert_not row.reload.deleted
    end

    test "bulk edit" do
      first = add(amount: -10_000, date: "2026-10-05", category: nil)
      second = add(amount: -5_000, date: "2026-11-05", category: nil)
      assert_delta do
        post bulk_users_budget_account_transactions_path(@plan.public_id, @checking.public_id), params: { operation: "delete", transaction_ids: [ first.public_id, second.public_id ] }
        assert first.reload.deleted && second.reload.deleted
      end
    end

    test "a payee rename alone gives an empty list" do
      payee = @plan.payees.create!(name: "Corner Shop")
      knowledge = plan_knowledge
      patch "/v1/plans/#{@plan.public_id}/payees/#{payee.public_id}", params: { payee: { name: "Corner Store" } }, headers: auth_headers, as: :json
      assert_response :ok
      assert_operator plan_knowledge, :>, knowledge
      assert_equal [], delta_months(knowledge)
    end

    test "a payee location alone gives an empty list" do
      payee = @plan.payees.create!(name: "Corner Shop")
      knowledge = plan_knowledge
      payee.payee_locations.create!(latitude: "1.0", longitude: "2.0")
      assert_equal [], delta_months(knowledge)
    end

    test "a scheduled transaction alone gives an empty list" do
      knowledge = plan_knowledge
      @plan.scheduled_transactions.create!(account: @checking, date_first: Date.new(2027, 1, 5), date_next: Date.new(2027, 1, 5), frequency: "monthly", amount: -5_000)
      assert_operator plan_knowledge, :>, knowledge
      assert_equal [], delta_months(knowledge)
    end

    # [engineering] the known limit: a new calendar month is not a write.
    test "a new calendar month with no write gives an empty list" do
      knowledge = plan_knowledge
      travel_to Time.utc(2027, 1, 16)
      assert_equal [], delta_months(knowledge)
      assert_includes full_months.map { |m| m["month"] }, "2027-01-01"
    end

    test "non-numeric and negative values return the list, a future value returns none" do
      assert_equal full_months, delta_months("abc")
      assert_equal full_months, delta_months(-5)
      assert_equal [], delta_months(plan_knowledge + 100)
    end

    private
      def assert_delta
        before, knowledge = snapshot
        yield
        delta = delta_months(knowledge)
        assert_not_empty delta
        assert_equal full_months, apply(before, delta)
      end

      def apply(before, delta)
        by_month = before.index_by { |m| m["month"] }.merge(delta.index_by { |m| m["month"] })
        by_month.values.sort_by { |m| m["month"] }
      end

      def snapshot
        [ full_months, plan_knowledge ]
      end

      def plan_knowledge
        @plan.reload.server_knowledge
      end

      def full_months
        get "/v1/plans/#{@plan.public_id}/months", headers: auth_headers
        assert_response :ok
        response.parsed_body.dig("data", "months")
      end

      def delta_months(knowledge)
        get "/v1/plans/#{@plan.public_id}/months", headers: auth_headers, params: { last_knowledge_of_server: knowledge }
        assert_response :ok
        response.parsed_body.dig("data", "months")
      end

      def auth_headers
        { "Authorization" => "Bearer #{@token}" }
      end

      def add(amount:, date:, category: @groceries, account: @checking, extra: {})
        attrs = { "account_id" => account.public_id, "date" => date, "amount" => amount, "cleared" => "cleared" }
        attrs["category_id"] = category.public_id if category
        @writer.persist_new!(@writer.build(attrs.merge(extra)))
      end

      def add_split(date:)
        @writer.persist_new!(@writer.build("account_id" => @checking.public_id, "date" => date, "amount" => -10_000, "cleared" => "cleared",
          "subtransactions" => [ { "amount" => -6_000, "category_id" => @groceries.public_id }, { "amount" => -4_000 } ]))
      end

      def update_row(row, attributes)
        put "/v1/plans/#{@plan.public_id}/transactions/#{row.public_id}", params: { transaction: attributes }, headers: auth_headers, as: :json
        assert_response :ok
      end

      def assign(category, month, amount)
        patch "/v1/plans/#{@plan.public_id}/months/#{month}/categories/#{category.public_id}", params: { category: { budgeted: amount } }, headers: auth_headers, as: :json
        assert_response :ok
      end

      def note(month, body)
        patch users_budget_month_note_path(@plan.public_id, month), params: { note: { body: body } }, headers: TURBO
        assert_response :see_other
      end
  end

  private
    def plan_knowledge
      @plan.reload.server_knowledge
    end

    def delta_months(knowledge)
      get "/v1/plans/#{@plan.public_id}/months", headers: auth_headers, params: { last_knowledge_of_server: knowledge }
      assert_response :ok
      response.parsed_body.fetch("data").fetch("months")
    end

    def auth_headers
      { "Authorization" => "Bearer #{@token}" }
    end
end
