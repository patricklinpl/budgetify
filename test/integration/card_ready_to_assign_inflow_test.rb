require "test_helper"

# A card row categorized to "Inflow: Ready to Assign" is money to assign only
# for the part that takes the card balance above zero (#399). Synthetic data.
class CardReadyToAssignInflowTest < ActionDispatch::IntegrationTest
  NOV = Date.new(2026, 11, 1)
  DEC = Date.new(2026, 12, 1)
  JAN = Date.new(2027, 1, 1)

  setup do
    travel_to Time.zone.local(2026, 12, 15, 12)
    @user = User.create!(email_address: "card-inflow@example.com", password: "password123")
    @plan = PlanLifecycle.create_plan(@user, name: "Card inflow")
    @inflow = @plan.categories.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
    @group = @plan.category_groups.create!(name: "Inflow test")
    @groceries = @group.categories.create!(budget: @plan, name: "Groceries test")
    @checking = account("Checking", "checking", 1_000_000)
    # Opened in November, so a purchase dated earlier in December follows it.
    travel_to(Time.zone.local(2026, 11, 30, 12)) { @card = account("Visa", "creditCard", -100_000) }
    assert_rta 1_000_000
  end

  # [reference: accounts/change_balance/line_of_credit_to_zero.json]
  test "a line of credit at -100 adjusted to 0 leaves Ready to Assign alone" do
    line = account("Line of credit", "lineOfCredit", -100_000)
    inflow line, 100_000
    assert_rta 1_000_000
  end

  test "an inflow that brings the card exactly to zero adds nothing" do
    inflow @card, 100_000
    assert_rta 1_000_000
  end

  # [inferred] month_rollover/preview/positive_card_balance.json
  test "only the part that takes the card past zero is added" do
    inflow @card, 150_000
    assert_rta 1_050_000
  end

  test "a card already above zero counts an inflow in full" do
    card = account("Prepaid card", "creditCard", 20_000)
    assert_rta 1_020_000
    inflow card, 30_000
    assert_rta 1_050_000
  end

  test "a positive opening balance on a new card counts in full" do
    account("Fresh card", "creditCard", 75_000)
    assert_rta 1_075_000
  end

  # [inferred] The formula applies to outflows in the category too.
  test "a negative row counts only for the part that takes the balance down from above zero" do
    inflow @card, -40_000
    assert_rta 1_000_000
    inflow @card, 200_000
    assert_rta 1_060_000
    inflow @card, -90_000
    assert_rta 1_000_000
  end

  test "a purchase dated earlier and added later recalculates the inflow" do
    inflow @card, 150_000
    assert_rta 1_050_000
    write @card, -30_000, @groceries, date: Date.new(2026, 12, 10)
    assert_rta 1_020_000
  end

  test "each card is measured against its own balance" do
    other = account("Second card", "creditCard", -40_000)
    inflow @card, 120_000
    inflow other, 70_000
    assert_rta 1_050_000
  end

  test "split lines carry the balance from line to line" do
    split @card, [ [ 60_000, @inflow ], [ 30_000, @groceries ], [ 50_000, @inflow ] ]
    assert_rta 1_040_000
  end

  test "editing the row through the v1 API recalculates it" do
    row = inflow @card, 150_000
    assert_rta 1_050_000
    put "/v1/plans/#{@plan.public_id}/transactions/#{row.public_id}", headers: api_headers, as: :json,
      params: { transaction: { amount: 180_000 } }
    assert_response :success
    assert_rta 1_080_000
    put "/v1/plans/#{@plan.public_id}/transactions/#{row.public_id}", headers: api_headers, as: :json,
      params: { transaction: { category_id: @groceries.public_id } }
    assert_response :success
    assert_equal 1_000_000, rta(DEC)
  end

  test "deleting the row and undoing the delete recalculate it" do
    row = inflow @card, 150_000
    sign_in_as(@user)
    post bulk_users_budget_account_transactions_path(@plan.public_id, @card.public_id), params: { operation: "delete", transaction_ids: [ row.public_id ] }
    assert row.reload.deleted
    assert_rta 1_000_000
    post users_budget_undo_path(@plan.public_id), headers: { "X-Turbo-Request-Id" => "t1" }
    assert_not row.reload.deleted
    assert_rta 1_050_000
  end

  test "the same rows on a cash account count in full" do
    cash = account("Overdrawn", "checking", 0)
    inflow cash, -100_000
    assert_rta 900_000
    inflow cash, 150_000
    assert_rta 1_050_000
  end

  test "months before the row are untouched and months after keep the counted amount" do
    inflow @card, 150_000
    assert_equal [ 0, 1_050_000, 1_050_000 ], [ rta(NOV), rta(DEC), rta(JAN) ]
    travel_to Time.zone.local(2027, 1, 5, 12)
    inflow @card, 25_000
    assert_equal [ 0, 1_050_000, 1_075_000 ], [ rta(NOV), rta(DEC), rta(JAN) ]
  end

  test "another plan's card has no effect" do
    other = PlanLifecycle.create_plan(@user, name: "Other plan")
    other_card = Account.open!(budget: other, attributes: { "name" => "Other card", "type" => "creditCard", "balance" => -500_000 })
    writer = TransactionWriter.new(other)
    writer.persist_new!(writer.build("account_id" => other_card.public_id, "date" => "2026-12-15", "amount" => 100_000, "cleared" => "cleared",
      "category_id" => other.categories.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME).public_id))
    assert_rta 1_000_000
    assert_equal 0, MonthSerializer.new(other.reload, DEC).as_json[:to_be_budgeted]
  end

  # The spec defines income as the total categorized to Ready to Assign.
  test "income and the internal category's activity stay the full amount" do
    inflow @card, 150_000
    get "/v1/plans/#{@plan.public_id}/months/2026-12-01", headers: api_headers
    month = response.parsed_body.dig("data", "month")
    assert_equal 1_050_000, month["to_be_budgeted"]
    assert_equal 1_150_000, month["income"]
    internal = month["categories"].find { |category| category["id"] == @inflow.public_id }
    assert_equal 1_150_000, internal["activity"]
  end

  test "a row created through the v1 API that only pays down debt adds nothing" do
    post "/v1/plans/#{@plan.public_id}/transactions", headers: api_headers, as: :json,
      params: { transaction: { account_id: @card.public_id, date: "2026-12-15", amount: 100_000, category_id: @inflow.public_id } }
    assert_response :created
    assert_rta 1_000_000
  end

  test "[engineering] the plan page's query count does not grow with the number of card rows" do
    sign_in_as(@user)
    inflow @card, 1_000
    get users_budget_path(@plan.public_id)
    few = count_queries { get users_budget_path(@plan.public_id) }
    assert_response :success
    12.times { inflow @card, 1_000 }
    get users_budget_path(@plan.public_id)
    many = count_queries { get users_budget_path(@plan.public_id) }
    assert_response :success
    assert_equal few, many
  end

  private
    def account(name, type, balance)
      Account.open!(budget: @plan, attributes: { "name" => name, "type" => type, "balance" => balance })
    end

    def inflow(account, amount, date: Date.current)
      write account, amount, @inflow, date: date
    end

    def write(account, amount, category, date: Date.current)
      writer = TransactionWriter.new(@plan)
      writer.persist_new!(writer.build("account_id" => account.public_id, "date" => date.iso8601, "amount" => amount,
        "category_id" => category.public_id, "cleared" => "cleared"))
    end

    def split(account, lines)
      writer = TransactionWriter.new(@plan)
      writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601, "amount" => lines.sum(&:first), "cleared" => "cleared",
        "subtransactions" => lines.map { |amount, category| { "amount" => amount, "category_id" => category.public_id } }))
    end

    def rta(month)
      MonthSerializer.new(@plan.reload, month).as_json[:to_be_budgeted]
    end

    def assert_rta(milliunits)
      assert_equal milliunits, rta(DEC)
    end

    def api_headers
      @api_headers ||= { "Authorization" => "Bearer #{@user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!}" }
    end

    def count_queries
      count = 0
      counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
      count
    end
end
