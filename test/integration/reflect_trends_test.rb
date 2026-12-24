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
    assert_equal [ "This Month", "Last 3 Months", "Last 6 Months", "Last 12 Months", "Year To Date", "Last Year", "All Dates" ], labels
    assert_select ".reflect-range__menu summary", text: "Oct 2026 \u2013 Dec 2026"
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
    prev = css_select(".reflect-range a[rel=prev]").first["href"]
    assert_includes prev, "start=2026-07"
    assert_includes prev, "end=2026-09"
    assert_includes prev, "accounts%5B%5D=#{@cash.public_id}"
    nxt = css_select(".reflect-range a[rel=next]").first["href"]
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
    foreign = Account.open!(budget: plan, attributes: { "name" => "Foreign", "type" => "cash", "balance" => 0 })
    page(accounts_filtered: "1", accounts: [ foreign.public_id, "zzz" ])
    assert_select "#trends-accounts summary", text: "All Accounts"
    assert_select "#trends-total", text: "$333.21"
    page(accounts: [ foreign.public_id ], categories: [ "zzz" ])
    assert_response :success
    get users_budget_reflect_trends_path(plan.public_id)
    assert_response :not_found
  end

  test "[engineering] Reflect shows five tabs, all linked; the current tab is marked" do
    page
    assert_select "nav[aria-label='Reflect reports'] a[aria-current='page']", text: "Spending Trends"
    assert_select "nav[aria-label='Reflect reports'] a", count: 5
    assert_select "nav[aria-label='Reflect reports'] span[aria-disabled=true]", count: 0
    get users_budget_reflect_net_worth_path(@plan.public_id)
    assert_select "nav[aria-label='Reflect reports'] a[aria-current='page']", text: "Net Worth"
    get users_budget_reflect_age_of_money_path(@plan.public_id)
    assert_select "nav[aria-label='Reflect reports'] a[aria-current='page']", text: "Age of Money"
    get users_budget_reflect_income_expense_path(@plan.public_id)
    assert_select "nav[aria-label='Reflect reports'] a[aria-current='page']", text: "Income v Expense"
    get users_budget_reflect_path(@plan.public_id)
    assert_select "nav[aria-label='Reflect reports'] a[aria-current='page']", text: "Spending Breakdown"
  end

  test "[engineering] the sidebar marks Reflect current on the Trends page" do
    page
    assert_select "nav[aria-label='Plan navigation'] a[aria-current='page']", text: "Reflect", count: 1
  end

  test "[reference] the category picker is a tree: groups with categories, search, Select All/None, Cancel and Done, no Credit Card Payments group" do
    page
    assert_select "#trends-categories summary", text: "All Categories"
    assert_select "#trends-categories input[type=search][placeholder=Search]", count: 1
    assert_select "#trends-categories button", text: "Select All"
    assert_select "#trends-categories button", text: "Select None"
    assert_select "#trends-categories button", text: "Cancel"
    assert_select "#trends-categories button[type=submit]", text: "Done"
    groups = css_select("#trends-categories fieldset").to_h { |f| [ f.at_css("legend").text.strip, f.css("input[name='categories[]']").map { |box| box.parent.text.strip } ] }
    assert_equal [ "Groceries" ], groups["Test Needs"]
    assert_equal [ "Loan payment" ], groups["TEST Audit"]
    assert_select "#trends-categories legend", text: /Credit Card Payments/, count: 0
    page(categories: [ @groceries.public_id ])
    assert_select "#trends-categories summary", text: "1 Selected Categories"
    assert_select "#trends-categories input[name='categories[]'][checked]", count: 1
    assert_select "#trends-categories input[name=uncategorized][checked]", count: 0
  end

  test "[reference] the account picker is grouped Cash Accounts and Credit Accounts; loan, tracking and closed accounts are not listed" do
    card = Account.open!(budget: @plan, attributes: { "name" => "Card A", "type" => "creditCard", "balance" => 0 })
    old = Account.open!(budget: @plan, attributes: { "name" => "Old savings", "type" => "savings", "balance" => 0 })
    old.update!(closed: true)
    Account.open!(budget: @plan, attributes: { "name" => "Brokerage", "type" => "otherAsset", "balance" => 10_000 })
    page
    legends = css_select("#trends-accounts legend").map { |l| l.text.strip }
    assert_equal [ "Cash Accounts", "Credit Accounts" ], legends
    names = css_select("#trends-accounts input[name='accounts[]']").map { |box| box.parent.text.strip }
    assert_includes names, "Cash"
    assert_includes names, "Card A"
    %w[Loan Brokerage].each { |name| assert_not_includes names, name }
    assert_not_includes names, "Old savings"
    assert_select "#trends-accounts input[value='#{card.public_id}']", count: 1
  end

  test "[engineering] the range button shows the window and the custom range keeps the filters" do
    page(accounts: [ @cash.public_id ], range: "last_6")
    assert_select ".reflect-range__menu summary", text: "Jul 2026 \u2013 Dec 2026"
    assert_select ".reflect-range__custom input[type=hidden][name='accounts[]'][value='#{@cash.public_id}']", count: 1
    assert_select "form.reflect-filters input[type=hidden][name=start][value='2026-07']", count: 1
  end

  def put_uncategorized(amount, date = "2026-12-04", memo: "TEST uncategorized probe", account: @cash)
    @writer.persist_new!(@writer.build("account_id" => account.public_id, "date" => date, "amount" => amount, "memo" => memo))
  end

  test "[reference] Uncategorized Transactions is the first picker entry and is checked by default under All Categories" do
    page
    assert_select "#trends-categories summary", text: "All Categories"
    first = css_select("#trends-categories .filter-picker__list > *").first
    assert_equal "Uncategorized Transactions", first.text.strip
    assert_select "#trends-categories input[name=uncategorized][value='1'][checked]", count: 1
  end

  test "[reference] an uncategorized outflow counts as spending by default, unchecking it removes it, and the label counts the entry when checked" do
    page
    assert_equal "$333.21", text("#trends-total")
    put_uncategorized(-7_000)
    page
    assert_equal "$340.21", text("#trends-total")
    assert_equal "$113.40", text("#trends-average")
    assert_select "svg#trends-chart rect title", text: /\AUncategorized Transactions: \$7\.00/
    assert_select "tr[data-month='2026-12'] [data-label='Compared to Average']", text: /↓ −\$106\.40 \(93\.8%\)/
    assert_select "tr[data-month='2026-11'] [data-label='Compared to Average']", text: /↑ \+\$219\.81 \(193\.8%\)/
    everything = @plan.categories.not_deleted.where(internal: false, payment_account_id: nil).map(&:public_id)
    page(filtered: 1, categories: everything)
    assert_equal "$333.21", text("#trends-total")
    assert_select "#trends-categories summary", text: "#{everything.size} Selected Categories"
    page(filtered: 1, uncategorized: 1, categories: [])
    assert_equal "$7.00", text("#trends-total")
    assert_equal "$2.33", text("#trends-average")
    assert_select "#trends-categories summary", text: "1 Selected Categories"
    assert_select "svg#trends-chart rect", count: 1
  end

  test "[unverified] uncategorized inflows, transfers, reconciliation adjustments and opening balances are not counted as spending" do
    put_uncategorized(5_000, memo: "refund")
    put_uncategorized(-6_000, memo: Account::RECONCILIATION_MEMO)
    page
    assert_equal "$333.21", text("#trends-total")
  end

  test "[engineering] an empty submitted selection means nothing is selected, not everything" do
    page(filtered: 1)
    assert_equal "$0.00", text("#trends-total")
    assert_select "#trends-categories summary", text: "0 Selected Categories"
  end
end
