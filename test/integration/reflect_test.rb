require "test_helper"

# #64 slice 2: Reflect > Spending Breakdown. [reference T] numbers are the
# audit's (REPORT-06/07/09, REPORT-CUSTOM-01) reproduced on a synthetic plan.
# The loan 300 is built as a categorized transfer to a loan account, which is
# an [engineering] shape and NOT reference paired-category parity (#66).
# Last 3 months anchor and share ordering are [engineering] rules.
class ReflectTest < ActionDispatch::IntegrationTest
  include ActiveSupport::Testing::TimeHelpers

  setup do
    travel_to Date.new(2026, 11, 30)
    @user = users(:one)
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Reflect plan")
    @writer = TransactionWriter.new(@plan)
    @cash = Account.open!(budget: @plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 1_000_000 })
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Loan", "type" => "personalLoan", "balance" => -500_000 })
    audit = @plan.category_groups.create!(name: "TEST Audit")
    needs = @plan.category_groups.create!(name: "Test Needs")
    @loan_cat = audit.categories.create!(budget: @plan, name: "Loan payment")
    @groceries = needs.categories.create!(budget: @plan, name: "Groceries")
    put(@cash, -300_000, "2026-11-10", @loan_cat, loan: true)
    put(@cash, -10_000, "2026-11-11", @groceries)
    put(@cash, -10_000, "2026-11-12", @groceries)
    put(@cash, -13_210, "2026-11-13", @groceries)
    @october = put(@cash, -20_000, "2026-10-05", @groceries)
  end

  teardown { travel_back }

  def put(account, amount, date, category, loan: false)
    attrs = { "account_id" => account.public_id, "date" => date, "amount" => amount, "category_id" => category&.public_id, "payee_name" => "Shop" }
    attrs["transfer_account_id"] = @loan.public_id if loan
    @writer.persist_new!(@writer.build(attrs))
  end

  def page(params = {}) = get(users_budget_reflect_path(@plan.public_id, params))
  def text(selector) = css_select(selector).first&.text.to_s.strip

  test "[engineering] Breakdown mirrors Trends standalone outflows in both views and scopes drills to the plan" do
    account = Account.open!(budget: @plan, attributes: { "name" => "Wallet", "type" => "cash", "balance" => 0 })
    put(account, -260_000, "2026-11-10", @groceries)
    put(account, -7_000, "2026-11-11", nil)
    put(account, 3_000, "2026-11-12", nil)
    foreign = PlanLifecycle.create_plan(@user, name: "Other plan")
    wallet = Account.open!(budget: foreign, attributes: { "name" => "Private", "type" => "cash", "balance" => 0 })
    writer = TransactionWriter.new(foreign)
    writer.persist_new!(writer.build("account_id" => wallet.public_id, "date" => "2026-11-11", "amount" => -9_000))
    ids = @plan.categories.not_deleted.where(internal: false, payment_account_id: nil).pluck(:public_id)

    %w[category group].each do |kind|
      args = { accounts: [ account.public_id ], by: kind.pluralize }
      key = "uncategorized-#{kind}"
      page(**args)
      assert_equal "$267.00", text("#reflect-total")
      assert_equal "All Categories", text("#breakdown-categories-trigger")
      assert_equal "Uncategorized Transactions", text("#breakdown-categories .filter-picker__list > label:first-child")
      assert_select "td[data-label=Share]", text: "2.6%"
      assert_select "td[data-label=Share]", text: "97.4%"
      page(**args, filtered: 1, categories: ids, uncategorized: 1)
      assert_equal "$267.00", text("#reflect-total")
      page(**args, filtered: 1, categories: ids, drill: key)
      assert_equal "$260.00", text("#reflect-total")
      assert_select "table[aria-label^='Transactions for']", count: 0

      [ [ 1, "$7.00" ], [ nil, "$0.00" ] ].each do |flag, total|
        page(**args, filtered: 1, uncategorized: flag)
        get css_select("a[rel=prev]").first["href"]
        get css_select("a[rel=next]").first["href"]
        assert_equal total, text("#reflect-total")
        assert_equal "#{flag || 0} Selected Categories", text("#breakdown-categories-trigger")
        next unless flag

        assert_select "td[data-label=Share]", text: "100.0%"
        get css_select("table[aria-label='Spending by #{kind}'] a").first["href"]
        assert_equal key, request.params["drill"]
        assert_select "table[aria-label='Transactions for Uncategorized Transactions'] tbody tr", count: 1, text: /Wallet.*\$7\.00/
        get css_select("a[aria-label='Close transactions for Uncategorized Transactions']").first["href"]
        assert_equal "$7.00", text("#reflect-total")
        assert_select "table[aria-label^='Transactions for']", count: 0
      end

      page(by: kind.pluralize, drill: key)
      assert_select "table[aria-label^='Transactions for'] tbody tr", count: 1, text: /Wallet/
      get users_budget_reflect_path(foreign.public_id, by: kind.pluralize, drill: key)
      assert_select "table[aria-label^='Transactions for'] tbody tr", count: 1, text: /Private.*\$9\.00/
    end
  end


  test "[engineering] the sidebar links Reflect and marks it current on the page" do
    page
    assert_response :success
    assert_select "nav[aria-label='Plan navigation'] a[href='#{users_budget_reflect_path(@plan.public_id)}'][aria-current='page']", text: "Reflect"
    assert_select "nav[aria-label='Plan navigation'] a[aria-current='page']", count: 1
    assert_select "span.app-shell-nav-item--inactive", text: "All Accounts"
  end

  test "[reference T] this month: 333.21 total, monthly 333.21, daily 11.11, loan 300 (90%) and Groceries 33.21 (10%)" do
    page
    assert_equal "$333.21", text("#reflect-total")
    assert_equal "$333.21", text("#reflect-monthly")
    assert_equal "$11.11", text("#reflect-daily")
    assert_select "table[aria-label='Spending by category'] tbody tr", count: 2
    assert_select "table[aria-label='Spending by category'] tbody tr:first-child", text: /Loan payment.*\$300\.00.*90\.0%.*1/m
    assert_select "table[aria-label='Spending by category'] tbody tr:last-child", text: /Groceries.*\$33\.21.*10\.0%.*3/m
  end

  test "one-month arrows shift both bounds and keep filters without carrying a drilldown" do
    args = { accounts: [ @cash.public_id ], categories: [ @groceries.public_id ], by: "groups" }
    page(**args, start: "2026-11", end: "2026-11", drill: @groceries.category_group.public_id)
    assert_select "h3", "Transactions: Test Needs"
    assert_select "nav[aria-label='Spending month'] a[rel=prev][aria-label='Previous range']" do |links|
      assert_equal users_budget_reflect_path(@plan.public_id, **args, start: "2026-10", end: "2026-10"), links.sole["href"]
      get links.sole["href"]
    end
    assert_equal "$20.00", text("#reflect-total")
    assert_select "h3", text: "Transactions: Test Needs", count: 0
    assert_select "table[aria-label='Spending by group']"
    assert_select "nav[aria-label='Spending month'] a[rel=next][aria-label='Next range']" do |links|
      assert_equal users_budget_reflect_path(@plan.public_id, **args, start: "2026-11", end: "2026-11"), links.sole["href"]
      get links.sole["href"]
    end
    assert_equal "$33.21", text("#reflect-total")
    assert_select "h3", text: "Transactions: Test Needs", count: 0
  end

  test "closing a group drilldown keeps the selected accounts, categories and custom range" do
    args = { accounts: [ @cash.public_id ], categories: [ @groceries.public_id ], by: "groups", start: "2026-10", end: "2026-11" }
    snapshot = -> { [ @plan.reload.server_knowledge, @cash.reload.balance, @cash.transactions.order(:id).pluck(:id, :amount, :date, :deleted) ] }
    original = snapshot.call
    page(**args, drill: @groceries.category_group.public_id)
    assert_equal "$53.21", text("#reflect-total")
    assert_select "table[aria-label='Transactions for Test Needs'] tbody tr", count: 4
    href = users_budget_reflect_path(@plan.public_id, **args)
    assert_select "a[aria-label='Close transactions for Test Needs']", text: "Close" do |links|
      assert_equal href, links.sole["href"]
    end
    get href
    assert_response :success
    assert_select "a", text: "Close", count: 0
    assert_select "table[aria-label='Transactions for Test Needs']", count: 0
    assert_select "table[aria-label='Spending by group'] tbody tr", count: 1, text: /Test Needs.*\$53\.21/
    assert_select "input#reflect_start[value='2026-10']"
    assert_select "input#reflect_end[value='2026-11']"
    assert_select "input[name='accounts[]'][value='#{@cash.public_id}'][checked]"
    assert_select "#breakdown-categories input[name='categories[]'][checked]", count: 1
    assert_select "#breakdown-categories input[name='categories[]'][value='#{@groceries.public_id}'][checked]"
    assert_equal "$53.21", text("#reflect-total")
    assert_equal original, snapshot.call
  end

  test "a selected Breakdown month returns through same-plan Reflect tabs without importing other report filters" do
    month = "2026-10"
    carry = { breakdown_return: "#{@plan.public_id}:#{month}" }
    page(start: month, end: month, accounts: [ @cash.public_id ], categories: [ @groceries.public_id ], by: "groups")
    trends = users_budget_reflect_trends_path(@plan.public_id, **carry)
    assert_select "nav[aria-label='Reflect reports'] a[href='#{trends}']", text: "Spending Trends"
    get trends
    assert_select "nav[aria-label='Reflect reports'] a", text: "Spending Breakdown" do |links|
      assert_equal users_budget_reflect_path(@plan.public_id, start: month, end: month), links.sole["href"]
    end
    assert_select "#trends-categories summary", text: "All Categories"
    assert_select "#trends-accounts summary", text: "All Accounts"
    assert_select "#trends-total", text: "$353.21"
    assert_select "form.reflect-filters input[type=hidden][name=breakdown_return][value='#{carry[:breakdown_return]}']"
    assert_select "form.reflect-range__custom input[type=hidden][name=breakdown_return][value='#{carry[:breakdown_return]}']"
    assert_select "a", text: "Export" do |links|
      refute_includes links.sole["href"], "breakdown_return"
    end
  end

  test "default or multi-month Breakdown links and foreign Reflect pages never pick a remembered single month" do
    other_plan = PlanLifecycle.create_plan(@user, name: "Another plan")
    foreign_user = users(:two)
    foreign_plan = PlanLifecycle.create_plan(foreign_user, name: "Foreign owner's plan")
    value = "#{@plan.public_id}:2026-10"
    page
    assert_select "nav[aria-label='Reflect reports'] a[href='#{users_budget_reflect_trends_path(@plan.public_id)}']", text: "Spending Trends"
    page(start: "2026-10", end: "2026-11")
    assert_select "nav[aria-label='Reflect reports'] a[href='#{users_budget_reflect_trends_path(@plan.public_id)}']", text: "Spending Trends"
    get users_budget_reflect_trends_path(other_plan.public_id, breakdown_return: value)
    assert_response :success
    assert_select "nav[aria-label='Reflect reports'] a[href='#{users_budget_reflect_path(other_plan.public_id)}']", text: "Spending Breakdown"
    assert_select "input[name=breakdown_return]", count: 0
    sign_out
    sign_in_as foreign_user
    get users_budget_reflect_trends_path(foreign_plan.public_id, breakdown_return: value)
    assert_response :success
    assert_select "nav[aria-label='Reflect reports'] a[href='#{users_budget_reflect_path(foreign_plan.public_id)}']", text: "Spending Breakdown"
    assert_select "input[name=breakdown_return]", count: 0
    get users_budget_reflect_trends_path(@plan.public_id, breakdown_return: value)
    assert_response :not_found
  end

  test "custom multi-month ranges keep their existing controls and have no month arrows" do
    page(start: "2026-10", end: "2026-11")
    assert_equal "$353.21", text("#reflect-total")
    assert_select "nav[aria-label='Spending month']", count: 0
    assert_select "input#reflect_start[value='2026-10']"
    assert_select "input#reflect_end[value='2026-11']"
    assert_select "a", text: "Last 3 months"
  end

  test "[reference T] custom Oct-Nov: 353.21 total, monthly 176.60, daily 5.79" do
    page(start: "2026-10", end: "2026-11")
    assert_equal "$353.21", text("#reflect-total")
    assert_equal "$176.60", text("#reflect-monthly")
    assert_equal "$5.79", text("#reflect-daily")
  end

  test "[reference T] deleting the October row keeps the Oct-Nov selection: 333.21, 166.60, 5.46, empty month stays in the divisor" do
    @writer.destroy!(@october)
    page(start: "2026-10", end: "2026-11")
    assert_equal "$333.21", text("#reflect-total")
    assert_equal "$166.60", text("#reflect-monthly")
    assert_equal "$5.46", text("#reflect-daily")
  end

  test "[engineering] Last 3 months starts at the earliest on-budget activity month, not three artificial months" do
    page
    assert_select "a", text: "Last 3 months" do |links|
      assert_includes links.first["href"], "start=2026-10"
      assert_includes links.first["href"], "end=2026-11"
    end
    @writer.destroy!(@october)
    page
    assert_select "a", text: "Last 3 months" do |links|
      assert_includes links.first["href"], "start=2026-11"
    end
  end

  test "[engineering] an opening-balance row does not anchor Last 3 months" do
    assert @plan.transactions.where(opening_balance: true).update_all(date: Date.new(2026, 9, 1)).positive?
    page
    assert_select "a", text: "Last 3 months" do |links|
      assert_includes links.first["href"], "start=2026-10"
    end
  end

  test "[engineering] Last 3 months never reaches back more than two months" do
    @plan.transactions.not_deleted.where(opening_balance: false).update_all(date: Date.new(2026, 5, 1))
    page
    assert_select "a", text: "Last 3 months" do |links|
      assert_includes links.first["href"], "start=2026-09"
    end
  end

  test "[reference T] groups: total preserved, TEST Audit 300 (90%), Needs 33.21 (10%)" do
    page(by: "groups")
    assert_equal "$333.21", text("#reflect-total")
    assert_select "table[aria-label='Spending by group'] tbody tr", count: 2
    assert_select "table[aria-label='Spending by group'] tbody tr:first-child", text: /TEST Audit.*\$300\.00.*90\.0%/m
    assert_select "table[aria-label='Spending by group'] tbody tr:last-child", text: /Test Needs.*\$33\.21.*10\.0%/m
  end

  test "[reference T shape] category filter changes summary and chart together, reset restores" do
    page(categories: [ @groceries.public_id ])
    assert_equal "$33.21", text("#reflect-total")
    assert_equal "$33.21", text("#reflect-chart .reflect-donut__hole strong")
    assert_select "ul[aria-label='Chart legend'] li", count: 1
    page
    assert_equal "$333.21", text("#reflect-total")
    assert_select "ul[aria-label='Chart legend'] li", count: 2
  end

  test "[engineering] chart gradient, legend and table come from the same slices" do
    page
    style = css_select("#reflect-chart").first["style"]
    assert_match(/conic-gradient\(.*0\.0% 90\.0333%.*90\.0333% 100\.0%/, style)
    assert_equal "$333.21", text("#reflect-chart .reflect-donut__hole strong")
    assert_equal 2, css_select("ul[aria-label='Chart legend'] li").size
    assert_includes css_select("#reflect-chart").first["aria-label"], "Groceries $33.21"
  end

  test "[reference T shape] account filter limits the rows and the total" do
    other = Account.open!(budget: @plan, attributes: { "name" => "Other", "type" => "checking", "balance" => 100_000 })
    put(other, -4_560, "2026-11-14", @groceries)
    page(accounts: [ other.public_id ])
    assert_equal "$4.56", text("#reflect-total")
    page
    assert_equal "$337.77", text("#reflect-total")
  end

  test "[reference T] drilldown lists the exact transactions for a category and agrees with the breakdown count" do
    @plan.update!(date_format: "DD/MM/YYYY")
    page(drill: @groceries.public_id)
    expected = [ [ "2026-11-11", "11/11/2026", "$10.00" ], [ "2026-11-12", "12/11/2026", "$10.00" ],
      [ "2026-11-13", "13/11/2026", "$13.21" ] ]
    assert_select "table[aria-label='Transactions for Groceries'] tbody tr", count: 3 do |rows|
      rows.zip(expected).each do |row, (iso, display, amount)|
        assert_select row, "td[data-label='Date'] time[datetime='#{iso}']", text: display
        assert_select row, "td[data-label='Account']", text: "Cash"
        assert_select row, "td[data-label='Payee']", text: "Shop"
        assert_select row, "td[data-label='Amount']", text: amount
      end
    end
  end

  test "[engineering] bad or inverted month params fall back to this month and never error" do
    [ { start: "nope" }, { start: "2026-13" }, { start: "2026-11", end: "2026-10" }, { end: "x" } ].each do |params|
      page(params)
      assert_response :success
      assert_equal "$333.21", text("#reflect-total")
    end
  end

  test "[engineering] ids from another plan are ignored, and another user's plan is a 404" do
    other_user = users(:two)
    foreign = PlanLifecycle.create_plan(other_user, name: "Foreign")
    foreign_cat = foreign.category_groups.create!(name: "G").categories.create!(budget: foreign, name: "Secret")
    page(categories: [ foreign_cat.public_id ], accounts: [ "nope" ], drill: foreign_cat.public_id)
    assert_response :success
    assert_equal "$333.21", text("#reflect-total")
    assert_select "table[aria-label^='Transactions for']", count: 0
    assert_not_includes response.body, "Secret"
    get users_budget_reflect_path(foreign.public_id)
    assert_response :not_found
  end

  test "[engineering] a net-refund category stays out of the chart and shares: no gradient stop past 100 percent" do
    refunds = @plan.category_groups.create!(name: "Refund group").categories.create!(budget: @plan, name: "Returns")
    put(@cash, 20_000, "2026-11-14", refunds)
    page
    assert_equal "$313.21", text("#reflect-total")
    style = css_select("#reflect-chart").first["style"]
    stops = style.scan(/(\d+(?:\.\d+)?)%/).flatten.map(&:to_f)
    assert stops.all? { |n| n.between?(0, 100) }, style
    assert_equal 100.0, stops.last
    assert_equal 2, css_select("ul[aria-label='Chart legend'] li").size
    assert_select "table[aria-label='Spending by category'] tbody tr:last-child", text: /Returns.*\$-?20\.00.*Refund/m
    assert_select "table[aria-label='Spending by category'] tbody tr", count: 3
    assert_select "#reflect-refund-note", text: /\$333\.21.*\$313\.21/m
    assert_select ".reflect-donut__hole", text: /Spending excluding refunds\s*\$333\.21/
    assert_equal "$313.21", text("#reflect-total")
    assert_select "table[aria-label='Spending by category'] tbody tr:first-child", text: /Loan payment.*\$300\.00.*90\.0%/m
  end

  test "[engineering] only net refunds in range: no chart, a note, no error" do
    refunds = @plan.category_groups.create!(name: "Refund group").categories.create!(budget: @plan, name: "Returns")
    put(@cash, 20_000, "2026-11-14", refunds)
    page(categories: [ refunds.public_id ])
    assert_response :success
    assert_select "#reflect-chart", count: 0
    assert_select "p[role=status]", text: /No category has net spending/
    assert_select "table tbody tr", text: /Returns.*Refund/m
  end

  test "[engineering] refunds that net total spending to zero do not error and keep the chart off signed shares" do
    refunds = @plan.category_groups.create!(name: "Refund group").categories.create!(budget: @plan, name: "Returns")
    put(@cash, 333_210, "2026-11-14", refunds)
    page
    assert_response :success
    assert_equal "$0.00", text("#reflect-total")
    assert_select ".reflect-donut__hole", text: /Spending excluding refunds\s*\$333\.21/
    assert_select "ul[aria-label='Chart legend'] li", text: /Loan payment: \$300\.00 \(90\.0%\)/
    style = css_select("#reflect-chart").first["style"]
    assert_no_match(/-\d|NaN|Infinity/, style)
    assert css_select("#reflect-chart").first["aria-label"].present?
    assert_select "table[aria-label='Spending by category'] tbody tr", text: /Returns.*Refund/m
  end

  test "[engineering] refunds exceeding all spending: negative total, no chart, no error" do
    refunds = @plan.category_groups.create!(name: "Refund group").categories.create!(budget: @plan, name: "Returns")
    put(@cash, 400_000, "2026-11-14", refunds)
    page
    assert_response :success
    assert_equal "-$66.79", text("#reflect-total").sub("$-", "-$")
    assert_select ".reflect-donut__hole", text: /Spending excluding refunds\s*\$333\.21/
    assert_match(/Net total after refunds/, css_select("#reflect-chart").first["aria-label"])
    assert_no_match(/-\d/, css_select("#reflect-chart").first["style"])
  end

  test "[engineering] an empty range shows a message and zeros, no chart" do
    page(start: "2026-01", end: "2026-01")
    assert_select "[role=status]", text: "No spending in this range."
    assert_equal "$0.00", text("#reflect-total")
    assert_equal "$0.00", text("#reflect-daily")
    assert_select "#reflect-chart", count: 0
  end

  test "[engineering] the form has labelled controls and a reset link" do
    page
    assert_select "label[for=reflect_start]"
    assert_select "input#reflect_start[type=month][value='2026-11']"
    assert_select "#breakdown-categories input[name=uncategorized][checked]"
    assert_select "fieldset legend", text: "Accounts"
    assert_select "a[href='#{users_budget_reflect_path(@plan.public_id)}']", text: "Reset"
  end
end
