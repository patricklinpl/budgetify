require "test_helper"

# Reflect > Spending Trends. [reference T] shape and numbers come from the
# capture on issue #64 (observed 2026-12-04): range Oct-Dec 2026, only November
# has spending (loan 300 in TEST Audit, groceries 33.21 in Needs), so total
# 333.21, average 111.07, rows newest first with "↓ −$111.07 (100.0%)",
# "↑ +$222.14 (200.0%)", "↓ −$111.07 (100.0%)". [engineering] layout details
# (SVG chart, preset links, disabled tabs) are named in the test titles.
# Synthetic data. The loan 300 is a categorized transfer to a loan account.
class ReflectTrendsTest < ActionDispatch::IntegrationTest
  include ActiveSupport::Testing::TimeHelpers

  setup do
    travel_to Date.new(2026, 12, 4)
    @user = users(:one)
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Trends plan")
    @writer = TransactionWriter.new(@plan)
    @cash = Account.open!(budget: @plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 1_000_000 })
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Loan", "type" => "personalLoan", "balance" => -500_000 })
    @audit = @plan.category_groups.create!(name: "TEST Audit")
    needs = @plan.category_groups.create!(name: "Test Needs")
    @loan_cat = @audit.categories.create!(budget: @plan, name: "Loan payment")
    @groceries = needs.categories.create!(budget: @plan, name: "Groceries")
    put(-300_000, "2026-11-10", @loan_cat, loan: true)
    put(-40_000, "2026-11-11", @groceries)
    put(-3_210, "2026-11-12", @groceries)
    put(10_000, "2026-11-13", @groceries) # a refund inside the category
  end

  teardown { travel_back }

  def put(amount, date, category, loan: false)
    attrs = { "account_id" => @cash.public_id, "date" => date, "amount" => amount, "category_id" => category.public_id, "payee_name" => "Shop" }
    attrs["transfer_account_id"] = @loan.public_id if loan
    @writer.persist_new!(@writer.build(attrs))
  end

  def page(params = {}) = get(users_budget_reflect_trends_path(@plan.public_id, params))
  def text(selector) = css_select(selector).first&.text.to_s.gsub(/\s+/, " ").strip

  test "[reference T] default range is Oct-Dec: Average Monthly Spending 111.07, Total Spending 333.21" do
    page
    assert_response :success
    assert_equal "$111.07", text("#trends-average")
    assert_equal "$333.21", text("#trends-total")
    assert_select "p", text: /Range: October 2026 to December 2026/
  end

  test "[reference T] table lists every month newest first with the arrow, signed amount and percent of the average" do
    page
    rows = css_select("table[aria-label='Spending by month'] tbody tr").map { |tr| tr.css("td").map { |td| td.text.gsub(/\s+/, " ").strip } }
    assert_equal [
      [ "December 2026", "$0.00", "↓ −$111.07 (100.0%)" ],
      [ "November 2026", "$333.21", "↑ +$222.14 (200.0%)" ],
      [ "October 2026", "$0.00", "↓ −$111.07 (100.0%)" ]
    ], rows
    assert_select "thead th", text: "Compared to Average"
    assert_select ".reflect-footnote", text: /highlights the difference between your spending in individual months and your average monthly spending/
  end

  test "[reference T] the chart has one column, for the month with spending, labelled MM/YY, with the group tooltip" do
    page
    assert_select "svg#trends-chart text", text: "11/26", count: 1
    assert_select "svg#trends-chart text", text: "10/26", count: 0
    assert_select "svg#trends-chart text", text: "12/26", count: 0
    assert_select "svg#trends-chart circle", count: 1
    assert_select "svg#trends-chart rect title", text: "TEST Audit: $300.00 (90.0% of Total)"
    assert_select "svg#trends-chart rect title", text: "Test Needs: $33.21 (10.0% of Total)"
  end

  test "[reference T] the Y axis runs $0.00 to $400.00 in $50.00 steps" do
    page
    labels = css_select("svg#trends-chart text").map { |n| n.text.strip }.grep(/\A\$/)
    assert_equal (0..8).map { |i| format("$%.2f", i * 50) }, labels
  end

  test "[reference T shape] a range with no spending says so and the table still lists the months" do
    page(start: "2026-08", end: "2026-09")
    assert_select "[role=status]", text: "No spending in this range."
    assert_select "svg#trends-chart", count: 0
    assert_equal [ "$0.00", "$0.00" ], css_select("table[aria-label='Spending by month'] tbody tr td:nth-child(2)").map { |n| n.text.strip }
    assert_equal "$0.00", text("#trends-average")
  end

  test "[reference] presets: This Month, Last 3 Months, Last 6 Months, Last 12 Months, Year To Date, Last Year, All Dates" do
    page
    labels = css_select(".reflect-presets a").map { |a| a.text.strip }
    assert_equal [ "Previous range", "This Month", "Last 3 Months", "Last 6 Months", "Last 12 Months", "Year To Date", "Last Year", "All Dates", "Next range" ], labels
    page(range: "this_month")
    assert_select "p", text: /Range: December 2026\./
    assert_equal "$0.00", text("#trends-total")
    page(range: "ytd")
    assert_select "p", text: /Range: January 2026 to December 2026/
    page(range: "last_year")
    assert_select "p", text: /Range: January 2025 to December 2025/
    assert_equal "$0.00", text("#trends-total")
    page(range: "all")
    assert_select "p", text: /Range: November 2026 to December 2026/
    assert_equal "$166.60", text("#trends-average") # 166.605, ties to the even cent like the audit's 176.605
  end

  test "[reference] the arrows move the window by its own length and keep the filters" do
    page(accounts: [ @cash.public_id ])
    prev = css_select(".reflect-presets a[rel=prev]").first["href"]
    assert_includes prev, "start=2026-07"
    assert_includes prev, "end=2026-09"
    assert_includes prev, "accounts%5B%5D=#{@cash.public_id}"
    nxt = css_select(".reflect-presets a[rel=next]").first["href"]
    assert_includes nxt, "start=2027-01"
    assert_includes nxt, "end=2027-03"
  end

  test "[reference T shape] the category filter changes the table and chart together" do
    page(categories: [ @groceries.public_id ])
    assert_equal "$33.21", text("#trends-total")
    assert_select "svg#trends-chart rect", count: 1
    assert_select "svg#trends-chart rect title", text: "Test Needs: $33.21 (100.0% of Total)"
  end

  test "[engineering] bad month params fall back to the default range, ids from another plan are ignored, another user's plan is a 404" do
    page(start: "nope", end: "2026-99")
    assert_response :success
    assert_select "p", text: /Range: October 2026 to December 2026/
    other = User.create!(email_address: "other-trends@example.com", password: "password123")
    plan = PlanLifecycle.create_plan(other, name: "Other plan")
    page(accounts: [ plan.accounts.first&.public_id || "zzz" ], categories: [ "zzz" ])
    assert_response :success
    get users_budget_reflect_trends_path(plan.public_id)
    assert_response :not_found
  end

  test "[engineering] Reflect shows five tabs: Breakdown and Trends link, the others are disabled; the current tab is marked" do
    page
    assert_select "nav[aria-label='Reflect reports'] a[aria-current='page']", text: "Spending Trends"
    assert_select "nav[aria-label='Reflect reports'] a", count: 2
    assert_select "nav[aria-label='Reflect reports'] span[aria-disabled=true]", count: 3
    get users_budget_reflect_path(@plan.public_id)
    assert_select "nav[aria-label='Reflect reports'] a[aria-current='page']", text: "Spending Breakdown"
  end

  test "[engineering] the sidebar marks Reflect current on the Trends page" do
    page
    assert_select "nav[aria-label='Plan navigation'] a[aria-current='page']", text: "Reflect", count: 1
  end
end
