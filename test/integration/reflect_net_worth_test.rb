require "test_helper"

# Reflect > Net Worth (#312). [reference] shape and numbers come from the
# capture on issue #312 (observed 2026-12-04): default range Sep-Dec 2026
# (Last 12 Months clamped to the earliest data month), Net Worth -$9,983.21,
# Assets $45.00, Debts -$10,028.21, Change in Net Worth down arrow -$9,983.21
# (0.0%), table newest first with "Monthly Change" and the footnote, and a CSV
# with one row per account plus a Net Worth row. Synthetic data reproduces the
# captured numbers: debts are a credit card -278.21 and a loan -9,750.00,
# assets are savings 45.00, all starting in November. The account row order
# rule, the tooltip and how the export reacts to filters are [unverified];
# creation order and filter-carry-over are [engineering].
class ReflectNetWorthTest < ActionDispatch::IntegrationTest
  include ActiveSupport::Testing::TimeHelpers

  setup do
    travel_to Date.new(2026, 12, 4)
    @user = users(:one)
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Net Worth plan")
    # Creation order fixes the CSV row order [engineering].
    @tracking = @plan.accounts.create!(name: "Tracking Asset", type: "otherAsset", on_budget: false)
    @credit = @plan.accounts.create!(name: "Credit A", type: "creditCard", on_budget: true)
    @cash = @plan.accounts.create!(name: "Cash", type: "cash", on_budget: true)
    @savings = @plan.accounts.create!(name: "Savings", type: "savings", on_budget: true)
    @loan = @plan.accounts.create!(name: "Loan", type: "personalLoan", on_budget: false)
    @closed = @plan.accounts.create!(name: "Old Account", type: "checking", on_budget: true)
    writer = TransactionWriter.new(@plan)
    add = lambda do |account, amount, date|
      writer.persist_new!(writer.build({ "account_id" => account.public_id, "date" => date, "amount" => amount, "payee_name" => "Shop" }))
    end
    # Earliest data month is September, with a zero month-end balance.
    add.call(@tracking, 10_000_000, "2026-09-02")
    add.call(@tracking, -10_000_000, "2026-09-25")
    # The closed account's first data month is October; its balance ends at 0.
    add.call(@closed, 500_000, "2026-10-03")
    add.call(@closed, -500_000, "2026-10-10")
    @closed.close!
    # November brings the captured balances.
    travel_to(Date.new(2026, 11, 15)) { @loan.adjust_balance!(-9_750_000) }
    travel_to Date.new(2026, 12, 4)
    add.call(@credit, -278_210, "2026-11-10")
    add.call(@savings, 45_000, "2026-11-20")
  end

  teardown { travel_back }

  def page(params = {}) = get(users_budget_reflect_net_worth_path(@plan.public_id, params))
  def text(selector) = css_select(selector).first&.text.to_s.gsub(/\s+/, " ").strip

  test "[reference] summary: Net Worth, Assets, Debts shown negative, Change with down arrow and 0.0% against a zero start" do
    page
    assert_response :success
    assert_equal "−$9,983.21", text("#nw-total")
    assert_equal "$45.00", text("#nw-assets")
    assert_equal "−$10,028.21", text("#nw-debts")
    assert_equal "↓ −$9,983.21 (0.0%)", text("#nw-change")
  end

  test "[reference] table lists every month in range newest first with net worth and monthly change" do
    page
    rows = css_select("table[aria-label='Net worth by month'] tbody tr").map { |tr| tr.css("td").map { |td| td.text.gsub(/\s+/, " ").strip } }
    assert_equal [
      [ "December 2026", "−$9,983.21", "$0.00 (0.0%)" ],
      [ "November 2026", "−$9,983.21", "−$9,983.21 (0.0%)" ],
      [ "October 2026", "$0.00", "$0.00 (0.0%)" ],
      [ "September 2026", "$0.00", "$0.00 (0.0%)" ]
    ], rows
    assert_select ".reflect-footnote", text: /highlights how much your net worth has changed month over month/
  end

  test "[engineering] chart: paired assets/debts columns per month, MM/YY label for every month, net worth dots and a negative axis" do
    page
    assert_select "#nw-chart" do |svg|
      assert_select svg, "rect.reflect-nw__assets", count: 4
      assert_select svg, "rect.reflect-nw__debts", count: 4
      assert_select svg, "circle.reflect-nw__dot", count: 4
      assert_select svg, "polyline.reflect-nw__line", count: 1
      assert_select svg, "text", text: "09/26"
      assert_select svg, "text", text: "12/26"
    end
    labels = css_select("#nw-chart text.reflect-columns__label").map { |node| node.text.strip }
    assert labels.any? { |label| label.start_with?("−$") }, "expected a negative Y axis label in #{labels.inspect}"
  end

  test "[reference] default range is Last 12 Months clamped to the earliest data month; This Month shows a single-month label" do
    page
    assert_select ".reflect-range summary", text: "Sep 2026 – Dec 2026"
    page(range: "this_month")
    assert_select ".reflect-range summary", text: "Dec 2026"
    rows = css_select("table[aria-label='Net worth by month'] tbody tr")
    assert_equal 1, rows.size
  end

  test "[reference] accounts picker groups Cash, Credit, Tracking and Closed Accounts; loans sit under Tracking" do
    page
    picker = css_select("#net-worth-accounts").first
    groups = picker.css("fieldset legend").map { |legend| legend.text.gsub(/\s+/, " ").strip }
    assert_equal [ "Cash", "Credit", "Tracking", "Closed Accounts" ], groups
    tracking = picker.css("fieldset")[2].css("label").map { |label| label.text.gsub(/\s+/, " ").strip }
    assert_includes tracking, "Tracking Asset"
    assert_includes tracking, "Loan"
  end

  test "[reference] no categories filter is offered" do
    page
    assert_select ".filter-picker", count: 1
    assert_select "#net-worth-categories", count: 0
  end

  test "[unverified] Share Your Progress renders disabled; Export links to the dialog carrying the range" do
    page
    assert_select ".reflect-exportbar button[disabled]", text: "Share Your Progress"
    assert_select ".reflect-exportbar a[href*='start=2026-09'][href*='end=2026-12']", text: "Export"
  end

  test "[engineering] the account filter scopes the summary, chart and table" do
    page(accounts: [ @credit.public_id ])
    assert_equal "−$278.21", text("#nw-total")
    assert_equal "$0.00", text("#nw-assets")
    assert_equal "−$278.21", text("#nw-debts")
    assert_select "#net-worth-accounts summary", text: "1 Selected Accounts"
  end

  test "[engineering] the export dialog carries the account filter as hidden accounts[] inputs (reviewer caveat, PR #315)" do
    get users_budget_reflect_net_worth_export_path(@plan.public_id, start: "2026-09", end: "2026-12", accounts: [ @credit.public_id, @loan.public_id ])
    assert_response :success
    values = css_select("form input[type=hidden][name='accounts[]']").map { |input| input["value"] }
    assert_equal [ @credit.public_id, @loan.public_id ].sort, values.sort
  end

  test "[reference] the export dialog uses the Export Report wording" do
    get users_budget_reflect_net_worth_export_path(@plan.public_id, start: "2026-09", end: "2026-12")
    assert_response :success
    assert_select "h1", text: "Export Report"
    assert_select "p", text: /All the requested data will be exported in CSV format/
  end

  test "[reference] the CSV has one quoted header, one row per account in creation order and a Net Worth row, with blanks before an account's first data month" do
    post users_budget_reflect_net_worth_export_path(@plan.public_id), params: { start: "2026-09", end: "2026-12" }
    assert_response :success
    assert_equal "budgetify-reflect-net-worth-2026-12-04.csv", response.headers["Content-Disposition"].match(/filename="([^"]+)"/)[1]
    lines = response.body.split("\r\n")
    assert_equal '"Account","Sep 2026","Oct 2026","Nov 2026","Dec 2026"', lines[0]
    assert_equal '"Tracking Asset",0.00,0.00,0.00,0.00', lines[1]
    assert_equal '"Credit A",,,-278.21,-278.21', lines[2]
    assert_equal '"Cash",0.00,0.00,0.00,0.00', lines[3]
    assert_equal '"Savings",,,45.00,45.00', lines[4]
    assert_equal '"Loan",,,-9750.00,-9750.00', lines[5]
    assert_equal '"Old Account",,0.00,0.00,0.00', lines[6]
    assert_equal '"Net Worth",0.00,0.00,-9983.21,-9983.21', lines[7]
    assert_equal 8, lines.size
  end

  test "[engineering] the export follows the account filter" do
    post users_budget_reflect_net_worth_export_path(@plan.public_id), params: { start: "2026-09", end: "2026-12", accounts: [ @credit.public_id ] }
    lines = response.body.split("\r\n")
    assert_equal [ '"Account","Sep 2026","Oct 2026","Nov 2026","Dec 2026"', '"Credit A",,,-278.21,-278.21', '"Net Worth",0.00,0.00,-278.21,-278.21' ], lines
  end

  test "[engineering] another user's plan is not reachable" do
    other = User.create!(email_address: "other-nw@example.com", password: "password123")
    plan = PlanLifecycle.create_plan(other, name: "Other plan")
    get users_budget_reflect_net_worth_path(plan.public_id)
    assert_response :not_found
  end
end
