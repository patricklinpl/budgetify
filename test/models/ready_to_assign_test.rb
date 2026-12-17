require "test_helper"

# #409 / #410 Ready to Assign with the money assigned in later months, and the
# lines that explain it.
# [reference] fixtures/undocumented/month_rollover/preview/next_month_preassignment.json:
# December 1,000.00 inflows, 170.00 assigned, 40.00 cash overspending. Before:
# December 830.00, January 790.00. After assigning 40.00 to Transportation in
# January: January 750.00, December 790.00.
class ReadyToAssignTest < ActiveSupport::TestCase
  setup do
    # The labels name December and January, so the clock is fixed (travel_back runs by itself).
    travel_to Date.new(2026, 12, 15)
    @user = User.create!(email_address: "rta410@example.com", password: "password123")
    @budget = PlanLifecycle.create_plan(@user, name: "RTA plan")
    @december = Date.current.beginning_of_month
    @january = @december.next_month
    @checking = Account.open!(budget: @budget, attributes: { "name" => "Checking", "type" => "checking", "balance" => 0 })
    @inflow = @budget.categories.not_deleted.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
    group = @budget.category_groups.create!(name: "Bills")
    @groceries = group.categories.create!(budget: @budget, name: "Groceries")
    @transportation = group.categories.create!(budget: @budget, name: "Transportation")
    @writer = TransactionWriter.new(@budget)
    add(@inflow, 1_000_000, "Pay")
    assign(@groceries, @december, 170_000)
    add(@groceries, -210_000, "Store") # overspent by 40.00 in cash
  end

  def add(category, amount, payee, account: @checking, date: Date.current)
    @writer.persist_new!(@writer.build("account_id" => account.public_id, "date" => date.iso8601, "amount" => amount,
      "category_id" => category&.public_id, "payee_name" => payee))
  end

  def assign(category, month, amount)
    MoneyMove.assign!(budget: @budget, category: category, month: month, amount: amount, user: @user)
  end

  def figure(month) = ReadyToAssign.for(@budget, month)

  def api_figure(month) = MonthSerializer.new(@budget, month).as_json.fetch(:to_be_budgeted)

  def lines(month) = figure(month).lines.to_h { |line| [ line.label, line.amount ] }

  test "the recorded figures before assigning in January [reference]" do
    assert_equal 830_000, figure(@december).total
    assert_equal 790_000, figure(@january).total
    assert_equal({ "Inflows to Ready to Assign" => 1_000_000, "Assigned in #{@december.strftime('%B')}" => -170_000 }, lines(@december).except("Ready to Assign left over from #{@december.prev_month.strftime('%B')}"))
    assert_equal({
      "Ready to Assign left over from #{@december.strftime('%B')}" => 830_000,
      "Cash overspending in #{@december.strftime('%B')}" => -40_000
    }, lines(@january))
  end

  test "assigning 40.00 in January lowers December to 790.00 and January to 750.00 [reference]" do
    assign(@transportation, @january, 40_000)

    assert_equal 790_000, figure(@december).total
    assert_equal 750_000, figure(@january).total
    december = lines(@december)
    assert_equal(-40_000, december.fetch("Assigned in future"))
    assert_equal 790_000, december.values.sum
    # [reference] The left-over line is December's total before its own future assignments.
    january = lines(@january)
    assert_equal 830_000, january.fetch("Ready to Assign left over from December")
    assert_equal(-40_000, january.fetch("Cash overspending in December"))
    assert_equal(-40_000, january.fetch("Assigned in January"))
    assert_equal 750_000, january.values.sum
    # The API's figure does not change.
    assert_equal 830_000, api_figure(@december)
    assert_equal 750_000, api_figure(@january)
  end

  test "removing the assignment restores both figures [reference]" do
    assign(@transportation, @january, 40_000)
    assign(@transportation, @january, 0)

    assert_equal 830_000, figure(@december).total
    assert_equal 790_000, figure(@january).total
    assert_not_includes lines(@december).keys, "Assigned in future"
  end

  test "past months have no Assigned in future line and subtract nothing [engineering] [unverified]" do
    # 3,000.00 of income in each of October, November and December, each assigned in its own month.
    plan = PlanLifecycle.create_plan(@user, name: "Past months")
    writer = TransactionWriter.new(plan)
    account = Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 0 })
    inflow = plan.categories.not_deleted.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
    rent = plan.category_groups.create!(name: "Fixed").categories.create!(budget: plan, name: "Rent")
    [ Date.new(2026, 10, 1), Date.new(2026, 11, 1), @december ].each do |month|
      writer.persist_new!(writer.build("account_id" => account.public_id, "date" => (month + 2).iso8601, "amount" => 3_000_000,
        "category_id" => inflow.public_id, "payee_name" => "Pay"))
      MoneyMove.assign!(budget: plan, category: rent, month: month, amount: 3_000_000, user: @user)
    end

    [ Date.new(2026, 10, 1), Date.new(2026, 11, 1), @december ].each do |month|
      figure = ReadyToAssign.for(plan, month)
      assert_equal 0, figure.total, month.to_s
      assert_not_includes figure.lines.map(&:label), "Assigned in future", month.to_s
    end
  end

  test "a negative sum of later assignments never raises the total [engineering] [unverified]" do
    assign(@transportation, @january, -25_000)

    assert_equal 830_000, figure(@december).total
    assert_not_includes lines(@december).keys, "Assigned in future"
    assert_equal 815_000, figure(@january).total
  end

  test "later assignments add up over months, hidden and payment categories included [engineering]" do
    card = Account.open!(budget: @budget, attributes: { "name" => "Card", "type" => "creditCard", "balance" => 0 })
    payment = @budget.categories.not_deleted.find_by!(payment_account_id: card.id)
    @groceries.update!(hidden: true)
    assign(@transportation, @january, 10_000)
    assign(@groceries, @january.next_month, 20_000)
    assign(payment, @january.next_month, 5_000)

    assert_equal(-35_000, lines(@december).fetch("Assigned in future"))
    assert_equal 795_000, figure(@december).total
  end

  test "over-assigned reads below zero [reference: assign_more_than_ready_to_assign.json]" do
    assign(@transportation, @december, 910_000)

    assert_equal(-80_000, figure(@december).total)
    assert_equal(-80_000, lines(@december).values.sum)
  end

  test "the previous month's uncategorized cash spending is part of cash overspending [inferred]" do
    add(nil, -15_000, "Cash", date: @december.prev_month)

    assert_equal(-15_000, lines(@december).fetch("Cash overspending in #{@december.prev_month.strftime('%B')}"))
    assert_equal 815_000, figure(@december).total
  end

  test "a positive card balance transfer is an inflow from a debt account [reference: positive_card_balance.json]" do
    card = Account.open!(budget: @budget, attributes: { "name" => "Card", "type" => "creditCard", "balance" => -20_000 })
    add(nil, 70_000, "Payment", account: card)

    figure = figure(@december)
    assert_equal figure.total, figure.lines.sum(&:amount)
    assert_equal api_figure(@december), figure.total
  end

  test "the lines add up to the total, and the total is the API figure less later assignments (seeded plans)" do
    rng = Random.new(409)
    seen = Hash.new(0)
    10.times do |index|
      budget = PlanLifecycle.create_plan(@user, name: "Seeded #{index}")
      writer = TransactionWriter.new(budget)
      cash = Account.open!(budget: budget, attributes: { "name" => "Cash", "type" => rng.rand(2).zero? ? "checking" : "savings", "balance" => rng.rand(0..300) * 1000 })
      card = Account.open!(budget: budget, attributes: { "name" => "Card", "type" => "creditCard", "balance" => -rng.rand(0..100) * 1000 })
      tracking = Account.open!(budget: budget, attributes: { "name" => "Track", "type" => "otherAsset", "on_budget" => false, "balance" => rng.rand(0..50) * 1000 })
      inflow = budget.categories.not_deleted.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
      group = budget.category_groups.create!(name: "Group")
      categories = Array.new(3) { |n| group.categories.create!(budget: budget, name: "C#{n}") }
      categories.last.update!(hidden: true)
      base = Date.current.beginning_of_month
      12.times do
        date = base.prev_month(rng.rand(0..3)) + rng.rand(0..10)
        account = [ cash, card, tracking ].sample(random: rng)
        category = (categories + [ inflow, nil ]).sample(random: rng)
        category = nil if account == tracking
        writer.persist_new!(writer.build("account_id" => account.public_id, "date" => date.iso8601, "amount" => rng.rand(-120..120) * 1000,
          "category_id" => category&.public_id, "payee_name" => "P"))
      end
      # Cash taken from the card: new money in the plan (Inflow from Debt Account).
      writer.persist_new!(writer.build("account_id" => card.public_id, "date" => (base.prev_month + 3).iso8601, "amount" => -rng.rand(10..80) * 1000,
        "payee_id" => cash.transfer_payee.public_id))
      (-3..2).each do |offset|
        categories.each do |category|
          next unless rng.rand(3).positive?

          MoneyMove.assign!(budget: budget, category: category, month: base.next_month(offset), amount: rng.rand(-60..90) * 1000, user: @user)
        end
      end

      (-4..3).each do |offset|
        month = base.next_month(offset)
        figure = ReadyToAssign.for(budget, month)
        later = MonthCategory.joins(:category).where(categories: { budget_id: budget.id, internal: false }).where("month_categories.month > ?", month).sum(:budgeted)
        figure.lines.each { |line| seen[line.label[/\A(Cash overspending|Assigned in future|Inflow from Debt|Inflows|Ready to Assign left)/]] += 1 }
        assert_equal figure.total, figure.lines.sum(&:amount), "plan #{index}, #{month}: lines vs total"
        # [engineering] [unverified] A month before the current one subtracts nothing.
        subtracted = month < base ? 0 : [ later, 0 ].max
        assert_equal MonthSerializer.new(budget, month).as_json.fetch(:to_be_budgeted) - subtracted, figure.total, "plan #{index}, #{month}: total vs API"
      end
    end
    # The generated plans must exercise the harder lines, or the sums prove little.
    [ "Cash overspending", "Assigned in future", "Inflow from Debt", "Inflows", "Ready to Assign left" ].each { |kind| assert_operator seen[kind], :>, 0, "no #{kind} line was generated" }
  end
end
