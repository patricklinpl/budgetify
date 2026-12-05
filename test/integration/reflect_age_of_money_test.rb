require "test_helper"

# Reflect > Age of Money (#312). [reference] shape from the capture addendum on
# issue #312 (observed 2026-12-04): page title, no filters/presets/table/export,
# empty card under the threshold, populated card "Current / <n> days", green
# area chart with white line and dots, two-line month/year X labels, Y labels
# "0 days"/"30 days" with a dotted 30-day line, and the shared Understanding
# card. The unlock rule and the calculation are [unverified] (see AgeOfMoney).
# Synthetic data: one $1000 inflow on Sep 1 and ten $10 outflows on Sep 27, so
# every outflow is exactly 26 days old and the page reads "26 days", the value
# in the capture.
class ReflectAgeOfMoneyTest < ActionDispatch::IntegrationTest
  include ActiveSupport::Testing::TimeHelpers

  setup do
    travel_to Date.new(2026, 12, 4)
    @user = users(:one)
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Age of Money plan")
    @cash = @plan.accounts.create!(name: "Cash", type: "cash", on_budget: true)
    writer = TransactionWriter.new(@plan)
    @add = lambda do |amount, date|
      writer.persist_new!(writer.build({ "account_id" => @cash.public_id, "date" => date, "amount" => amount, "payee_name" => "Shop" }))
    end
  end

  teardown { travel_back }

  def populate
    @add.call(1_000_000, "2026-09-01")
    10.times { @add.call(-10_000, "2026-09-27") }
  end

  def page(params = {}) = get(users_budget_reflect_age_of_money_path(@plan.public_id, params))

  test "[reference] populated page: Current card reads 26 days, no filters, presets, table or export" do
    populate
    page
    assert_response :success
    assert_select "h2", text: "Age of Money"
    assert_select "#aom-days", text: "26 days"
    assert_select ".reflect-filterbar", count: 0
    assert_select "table", count: 0
    assert_select "a", text: "Export", count: 0
    assert_select ".reflect-aom__about h3", text: "Understanding Age of Money"
    assert_select "nav[aria-label='Reflect reports'] a[aria-current='page']", text: "Age of Money"
  end

  test "[reference] chart: green area, white line with a dot per month, two-line X labels, 0 and 30 day axis with a dotted guide" do
    populate
    page
    assert_select "#aom-chart" do |svg|
      assert_select svg, "path.reflect-aom__area", count: 1
      assert_select svg, "polyline.reflect-aom__line", count: 1
      assert_select svg, "circle.reflect-aom__dot", count: 4 # Sep, Oct, Nov, Dec [engineering: data window]
      assert_select svg, "line.reflect-aom__guide", count: 1
      assert_select svg, "text", text: "0 days"
      assert_select svg, "text", text: "30 days"
      assert_select svg, "tspan", text: "Oct"
      assert_select svg, "tspan", text: "2026"
    end
  end

  test "[reference] empty state below the threshold: 7 transactions keep the Spend more money card, with the Budgetify brand [engineering]" do
    @add.call(1_000_000, "2026-09-01")
    6.times { @add.call(-10_000, "2026-09-27") }
    page
    assert_select ".reflect-aom__empty h3", text: "Spend more money!"
    assert_select ".reflect-aom__empty p", text: "Strange advice, we know. Budgetify needs a minimum of 10 transactions to calculate your Age of Money."
    assert_select "#aom-chart", count: 0
    assert_select ".reflect-aom__about h3", text: "Understanding Age of Money"
  end

  test "[engineering] an outflow dated before its funding inflow counts as 0 days old, never negative" do
    10.times { @add.call(-10_000, "2026-09-27") }
    @add.call(1_000_000, "2026-10-15")
    page
    assert_equal 0, AgeOfMoney.new(@plan).days
    assert_select "#aom-days", text: "0 days"
    # Every dot sits on the 0 line, not below it.
    zero_y = css_select("#aom-chart circle.reflect-aom__dot").map { |dot| dot["cy"] }.uniq
    assert_equal 1, zero_y.size
    assert_select "#aom-chart[aria-label*='0 days']"
  end

  test "[unverified] 10 transactions unlock the page [engineering: threshold]" do
    @add.call(1_000_000, "2026-09-01")
    9.times { @add.call(-10_000, "2026-09-27") }
    page
    assert_select "#aom-days", text: "26 days"
    assert_select ".reflect-aom__empty", count: 0
  end

  test "[engineering] credit, loan and tracking account transactions do not count toward the threshold" do
    credit = @plan.accounts.create!(name: "Card", type: "creditCard", on_budget: true)
    loan = @plan.accounts.create!(name: "Loan", type: "personalLoan", on_budget: false)
    writer = TransactionWriter.new(@plan)
    [ credit, loan ].each do |account|
      5.times do |i|
        writer.persist_new!(writer.build({ "account_id" => account.public_id, "date" => "2026-09-0#{i + 1}", "amount" => -10_000, "payee_name" => "Shop" }))
      end
    end
    page
    assert_select ".reflect-aom__empty h3", text: "Spend more money!"
  end

  test "[engineering] another user's plan is not reachable" do
    other = User.create!(email_address: "other-aom@example.com", password: "password123")
    plan = PlanLifecycle.create_plan(other, name: "Other plan")
    get users_budget_reflect_age_of_money_path(plan.public_id)
    assert_response :not_found
  end
end
