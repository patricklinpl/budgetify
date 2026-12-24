require "test_helper"

# #64 REPORT-07 on the L15 shape: the L14 November 333.21 history (loan 300 as
# the [engineering] categorized-transfer shape, Groceries 10 + 10 + 13.21) plus
# a saved October 15 expense of 20 from Savings. Income v Expense columns,
# Spending Trends deviations, and the Groceries October cell drilldown to the
# exact Savings / October 15 / payee / 20 row. Synthetic data only.
class IncomeExpenseDrilldownTest < ActionDispatch::IntegrationTest
  include ActiveSupport::Testing::TimeHelpers

  setup do
    travel_to Time.zone.local(2026, 11, 30, 10, 0)
    @user = users(:one)
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "L15 plan")
    @writer = TransactionWriter.new(@plan)
    @cash = Account.open!(budget: @plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 1_000_000 })
    @savings = Account.open!(budget: @plan, attributes: { "name" => "Savings", "type" => "savings", "balance" => 500_000 })
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Loan", "type" => "personalLoan", "balance" => -500_000 })
    audit = @plan.category_groups.create!(name: "TEST Audit")
    needs = @plan.category_groups.create!(name: "Needs")
    @loan_cat = audit.categories.create!(budget: @plan, name: "Loan payment")
    @groceries = needs.categories.create!(budget: @plan, name: "Groceries")
    put(@cash, -300_000, "2026-11-10", category: @loan_cat, transfer: @loan)
    put(@cash, -10_000, "2026-11-11", category: @groceries, payee: "Corner Shop")
    put(@cash, -10_000, "2026-11-12", category: @groceries, payee: "Corner Shop")
    put(@cash, -13_210, "2026-11-13", category: @groceries, payee: "Corner Shop")
    @october = put(@savings, -20_000, "2026-10-15", category: @groceries, payee: "Farm Stand", memo: "TEST October")
  end

  teardown { travel_back }

  def put(account, amount, date, category: nil, payee: nil, memo: nil, transfer: nil)
    attrs = { "account_id" => account.public_id, "date" => date, "amount" => amount }
    attrs["category_id"] = category.public_id if category
    attrs["payee_name"] = payee if payee
    attrs["memo"] = memo if memo
    attrs["transfer_account_id"] = transfer.public_id if transfer
    transaction = @writer.build(attrs)
    @writer.persist_new!(transaction)
    transaction
  end

  RANGE = { start: "2026-10", end: "2026-11" }.freeze

  def ive(params = {}) = get(users_budget_reflect_income_expense_path(@plan.public_id, RANGE.merge(params)))
  def cells(selector) = css_select(selector).first.css("td").map { |td| td.text.gsub(/\s+/, " ").strip }
  def drill_rows = css_select("#ive-drilldown tbody tr").map { |tr| tr.css("td").map { |td| td.text.strip } }

  def drill_link(category_key, month)
    css_select("a.reflect-ive__drill").find { |a| a["href"].include?("drill=#{category_key}") && a["href"].include?("drill_month=#{month}") }
  end

  test "[reference T] REPORT-07 Income v Expense Oct/Nov/Average/Total: expenses −20/−333.21/−176.60/−353.21, zero income" do
    ive
    assert_response :success
    assert_equal [ "Total Expenses", "−$20.00", "−$333.21", "−$176.60", "−$353.21" ], cells("#ive-total-expenses")
    assert_equal [ "Total Income", "$0.00", "$0.00", "$0.00", "$0.00" ], cells("#ive-total-income")
    assert_equal [ "Net Income", "−$20.00", "−$333.21", "−$176.60", "−$353.21" ], cells("#ive-net-income")
  end

  test "[reference T] REPORT-07 Spending Trends Oct 20 / Nov 333.21, total 353.21, average 176.60, deviations ∓156.60 and 88.7%" do
    get users_budget_reflect_trends_path(@plan.public_id, RANGE)
    assert_equal "$353.21", css_select("#trends-total").first.text.strip
    assert_equal "$176.60", css_select("#trends-average").first.text.strip
    rows = css_select("table[aria-label='Spending by month'] tbody tr").map { |tr| tr.css("td").map { |td| td.text.gsub(/\s+/, " ").strip } }
    assert_equal [
      [ "November 2026", "$333.21", "↑ +$156.60 (88.7%)" ],
      [ "October 2026", "$20.00", "↓ −$156.60 (88.7%)" ]
    ], rows
  end

  test "[reference T] REPORT-07 the Groceries October cell opens the exact Savings / October 15 / payee / 20 drilldown" do
    ive
    link = drill_link(@groceries.public_id, "2026-10")
    assert link, "Groceries October cell is a link"
    assert_equal "−$20.00", link.text.strip
    assert_equal "Groceries, October 2026: −$20.00. Show transactions", link["aria-label"]
    assert_includes link["href"], "start=2026-10"
    assert_includes link["href"], "end=2026-11"
    assert link["href"].end_with?("#ive-drilldown"), link["href"]

    get link["href"]
    assert_response :success
    assert_select "#ive-drilldown h3", "Transactions: Groceries, October 2026"
    assert_equal [ [ "10/15/2026", "Savings", "Farm Stand", "TEST October", "−$20.00" ] ], drill_rows
    assert_equal [ "Total", "−$20.00" ], cells("#ive-drilldown-total")
    assert_select "td.reflect-ive__cell--current a[aria-current=true]", text: "−$20.00", count: 1
    # The report is unchanged by opening a drilldown.
    assert_equal [ "Total Expenses", "−$20.00", "−$333.21", "−$176.60", "−$353.21" ], cells("#ive-total-expenses")
    assert_select "#ive-drilldown a", text: "Close"
  end

  test "[engineering] November Groceries lists three rows oldest first that sum to the cell; the plan date format applies" do
    @plan.update!(date_format: "DD/MM/YYYY")
    ive(drill: @groceries.public_id, drill_month: "2026-11")
    assert_equal [
      [ "11/11/2026", "Cash", "Corner Shop", "", "−$10.00" ],
      [ "12/11/2026", "Cash", "Corner Shop", "", "−$10.00" ],
      [ "13/11/2026", "Cash", "Corner Shop", "", "−$13.21" ]
    ], drill_rows
    assert_equal [ "Total", "−$33.21" ], cells("#ive-drilldown-total")
    ive(drill: @loan_cat.public_id, drill_month: "2026-11")
    rows = drill_rows
    assert_equal 1, rows.size
    assert_equal [ "10/11/2026", "Cash" ], rows.first.first(2)
    assert_equal "−$300.00", rows.first.last
  end

  test "[engineering] months with no rows are plain cells; income and total cells are not linked" do
    ive
    assert_nil drill_link(@loan_cat.public_id, "2026-10")
    assert drill_link(@loan_cat.public_id, "2026-11")
    assert_equal 3, css_select("a.reflect-ive__drill").size
    assert_select "#ive-total-expenses a", count: 0
    assert_select "#ive-total-income a", count: 0
    assert_select "#ive-net-income a", count: 0
  end

  test "[engineering] the drilldown keeps the account and category filters, and a filtered-out cell has no drilldown" do
    ive(accounts_filtered: "1", drill: @groceries.public_id, drill_month: "2026-10")
    assert_select "#ive-drilldown", count: 0
    assert_select "#ive-total-expenses td", text: "$0.00", count: 4

    ive(accounts: [ @cash.public_id ])
    assert_nil drill_link(@groceries.public_id, "2026-10")
    link = drill_link(@groceries.public_id, "2026-11")
    assert_includes link["href"], "accounts%5B%5D=#{@cash.public_id}"
    ive(accounts: [ @cash.public_id ], drill: @groceries.public_id, drill_month: "2026-10")
    assert_response :success
    assert_select "#ive-drilldown", count: 0

    ive(filtered: "1", categories: [ @loan_cat.public_id ], drill: @groceries.public_id, drill_month: "2026-10")
    assert_select "#ive-drilldown", count: 0
  end

  test "[engineering] Uncategorized outflows drill down under the uncategorized key" do
    put(@cash, -7_000, "2026-11-20", memo: "TEST uncategorized probe")
    ive
    link = drill_link("uncategorized", "2026-11")
    assert link
    get link["href"]
    assert_select "#ive-drilldown h3", "Transactions: Uncategorized, November 2026"
    assert_equal [ [ "11/20/2026", "Cash", "", "TEST uncategorized probe", "−$7.00" ] ], drill_rows
  end

  test "[engineering] bad drill params, an out-of-range month and another plan's category show no drilldown and never error" do
    foreign = PlanLifecycle.create_plan(users(:two), name: "Foreign")
    secret = foreign.category_groups.create!(name: "G").categories.create!(budget: foreign, name: "Secret")
    [
      { drill: @groceries.public_id, drill_month: "2026-09" },
      { drill: @groceries.public_id, drill_month: "nope" },
      { drill: @groceries.public_id },
      { drill: "", drill_month: "2026-10" },
      { drill: "missing", drill_month: "2026-10" },
      { drill: secret.public_id, drill_month: "2026-10" }
    ].each do |params|
      ive(params)
      assert_response :success
      assert_select "#ive-drilldown", count: 0
      assert_equal [ "Total Expenses", "−$20.00", "−$333.21", "−$176.60", "−$353.21" ], cells("#ive-total-expenses")
    end
    assert_not_includes response.body, "Secret"
    get users_budget_reflect_income_expense_path(foreign.public_id, drill: secret.public_id, drill_month: "2026-10")
    assert_response :not_found
  end

  test "[reference T] after deleting the October row the drilldown URL shows nothing and October is $0.00" do
    @writer.destroy!(@october)
    ive(drill: @groceries.public_id, drill_month: "2026-10")
    assert_response :success
    assert_select "#ive-drilldown", count: 0
    assert_equal [ "Total Expenses", "$0.00", "−$333.21", "−$166.60", "−$333.21" ], cells("#ive-total-expenses")
  end
end
