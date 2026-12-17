require "test_helper"

# Whole-plan Auto-Assign: Underfunded, Reset Available Amounts, Reset Assigned
# Amounts. Synthetic data. [reference] = figures seen in the reference test plan
# (RTA 90; overspent 15 with a target of 50; overspent 5; funded in that order
# and the last one partly funded); [engineering] = everything else.
class AutoAssignTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email_address: "autoassign@example.com", password: "password123")
    @budget = PlanLifecycle.create_plan(@user, name: "Auto-Assign plan")
    @month = Date.current.beginning_of_month
    @account = @budget.accounts.create!(name: "Checking", type: "checking", balance: 0)
    bills = @budget.category_groups.create!(name: "Bills")
    wants = @budget.category_groups.create!(name: "Wants")
    @rent = bills.categories.create!(budget: @budget, name: "Rent")
    @dining = wants.categories.create!(budget: @budget, name: "Dining")
    @groceries = wants.categories.create!(budget: @budget, name: "Groceries")
    @transport = wants.categories.create!(budget: @budget, name: "Transport")
    MonthlyTarget.set!(@rent, 50_000, month: @month)
    MonthlyTarget.set!(@groceries, 10_000, month: @month)
    MonthlyTarget.set!(@transport, 120_000, month: @month)
    spend(@rent, 15_000)
    spend(@dining, 5_000)
    ready_to(90_000)
    @history = UndoHistory.new(user: @user, budget: @budget, session_key: "s1", token: "tok")
  end

  def spend(category, amount)
    @budget.transactions.create!(account: @account, date: @month, amount: -amount, category: category).apply_amounts!(1)
  end

  # Income goes on the internal Inflow category; add whatever brings Ready to Assign to the amount.
  def ready_to(amount)
    inflow = @budget.categories.find_by!(internal: true, name: "Inflow: Ready to Assign")
    @budget.transactions.create!(account: @account, date: @month, amount: amount - rta, category: inflow).apply_amounts!(1)
  end

  def rta = MonthSerializer.new(@budget, @month).as_json.fetch(:to_be_budgeted)

  def figures(category)
    data = CategorySerializer.as_json(category.reload, month: @month)
    [ data[:budgeted], data[:balance] ]
  end

  def plan(kind) = AutoAssign.build(@budget, kind, month: @month)

  def apply(kind)
    AutoAssign.apply!(budget: @budget, kind: kind, user: @user, expected_digest: plan(kind).digest, history: @history, month: @month)
  end

  def deltas(kind) = plan(kind).lines.to_h { |l| [ l.category.name, l.delta ] }

  test "starting figures" do
    assert_equal 90_000, rta
    assert_equal [ 0, -15_000 ], figures(@rent)
  end

  test "[inferred] money goes in the order shown on the plan, not in creation order, so a moved category is funded first when money is short (#411)" do
    PlanOrder.move_category!(@transport, group: @groceries.category_group, before: @dining)
    lines = plan("underfunded").lines
    assert_equal [ [ "Rent", 50_000, false ], [ "Dining", 5_000, false ], [ "Transport", 35_000, true ] ],
      lines.map { |l| [ l.category.name, l.delta, l.partial ] }
    assert_not_includes lines.map { |l| l.category.name }, "Groceries", "no money is left for it"
  end

  test "[reference] Underfunded with 90 ready: overspent first, same money covers the target, last one partly funded" do
    lines = plan("underfunded").lines
    assert_equal [ [ "Rent", 50_000, false ], [ "Dining", 5_000, false ], [ "Groceries", 10_000, false ], [ "Transport", 25_000, true ] ],
      lines.map { |l| [ l.category.name, l.delta, l.partial ] }
    assert_equal 1, plan("underfunded").partial_count
    assert_equal 3, plan("underfunded").full_count
    apply("underfunded")
    assert_equal [ 50_000, 35_000 ], figures(@rent)
    assert_equal [ 5_000, 0 ], figures(@dining)
    assert_equal [ 10_000, 10_000 ], figures(@groceries)
    assert_equal [ 25_000, 25_000 ], figures(@transport)
    assert_equal 0, rta
  end

  test "[reference] the needed total counts the overspend and the targets (50 + 5 + 10 + 120)" do
    assert_equal 185_000, plan("underfunded").needed
    assert_equal 185_000, AutoAssign.underfunded_total(@budget, month: @month)
  end

  test "[engineering] an overspend larger than the target remainder needs the overspend" do
    spend(@groceries, 30_000)
    assert_equal(-30_000, figures(@groceries).last)
    assert_equal 30_000, deltas("underfunded")["Groceries"]
  end

  test "[engineering] with more money than needed everything is fully funded and nothing is partial" do
    ready_to(500_000)
    plan = plan("underfunded")
    assert_equal 0, plan.partial_count
    assert_equal 4, plan.full_count
    apply("underfunded")
    assert_equal [ 120_000, 120_000 ], figures(@transport)
    assert_equal [], plan("underfunded").lines
  end

  test "[engineering] no Ready to Assign money means nothing is listed" do
    ready_to(0)
    assert_operator rta, :<=, 0
    assert_equal [], plan("underfunded").lines
    assert_raises(AutoAssign::Refused) { apply("underfunded") }
  end

  test "[engineering] ties and order follow the plan order: group, then category" do
    ready_to(20_000)
    names = plan("underfunded").lines.map { |l| [ l.category.name, l.delta ] }
    assert_equal [ [ "Rent", 20_000 ] ], names
  end

  test "[engineering] other target kinds and hidden categories are left out, and other target kinds are counted" do
    weekly = @rent.category_group.categories.create!(budget: @budget, name: "Yearly")
    weekly.update!(goal_type: "NEED", goal_cadence: 13, goal_cadence_frequency: 1, goal_target: 40_000)
    hidden = @rent.category_group.categories.create!(budget: @budget, name: "Hidden one", hidden: true)
    MonthlyTarget.set!(hidden, 70_000, month: @month)
    names = plan("underfunded").lines.map { |l| l.category.name }
    assert_not_includes names, "Yearly"
    assert_not_includes names, "Hidden one"
    assert_equal 1, plan("underfunded").skipped
    assert_equal 185_000, plan("underfunded").needed
  end

  test "[engineering] a category in a hidden group is left out" do
    group = @budget.category_groups.create!(name: "Tucked away", hidden: true)
    cat = group.categories.create!(budget: @budget, name: "Tucked")
    MonthlyTarget.set!(cat, 70_000, month: @month)
    assert_not_includes plan("underfunded").lines.map { |l| l.category.name }, "Tucked"
    assert_equal 185_000, plan("underfunded").needed
  end

  test "[reference] Reset Available Amounts: overspent go up, rows at 0 are not listed" do
    assert_equal({ "Rent" => 15_000, "Dining" => 5_000 }, deltas("reset_available"))
    apply("reset_available")
    assert_equal [ 15_000, 0 ], figures(@rent)
    assert_equal [ 5_000, 0 ], figures(@dining)
    assert_equal 70_000, rta
    assert_equal({}, deltas("reset_available"))
  end

  test "[reference] Reset Available Amounts after funding: money goes back (assigned minus available)" do
    apply("underfunded")
    assert_equal({ "Rent" => -35_000, "Groceries" => -10_000, "Transport" => -25_000 }, deltas("reset_available"))
    apply("reset_available")
    assert_equal [ 15_000, 0 ], figures(@rent)
    assert_equal [ 0, 0 ], figures(@groceries)
    assert_equal [ 0, 0 ], figures(@transport)
    assert_equal 70_000, rta
  end

  test "[reference] Reset Assigned Amounts sets assigned to 0 for every category that has some, back to the start" do
    apply("reset_available")
    assert_equal({ "Rent" => -15_000, "Dining" => -5_000 }, deltas("reset_assigned"))
    apply("reset_assigned")
    assert_equal [ 0, -15_000 ], figures(@rent)
    assert_equal [ 0, -5_000 ], figures(@dining)
    assert_equal 90_000, rta
  end

  test "[engineering] nothing is written to transactions or balances, and Activity is unchanged" do
    transactions = @budget.transactions.pluck(:id, :amount)
    balance = @account.reload.balance
    apply("underfunded")
    assert_equal transactions, @budget.transactions.pluck(:id, :amount)
    assert_equal balance, @account.reload.balance
    assert_equal(-15_000, CategorySerializer.as_json(@rent.reload, month: @month)[:activity])
  end

  test "[engineering] each apply is one Undo step; Undo restores the figures and Redo repeats" do
    before = [ figures(@rent), figures(@transport), rta ]
    apply("underfunded")
    after = [ figures(@rent), figures(@transport), rta ]
    assert_equal 1, @budget.reload.then { UndoStep.where(budget: @budget).count }
    @history.undo!
    assert_equal before, [ figures(@rent), figures(@transport), rta ]
    @history.redo!
    assert_equal after, [ figures(@rent), figures(@transport), rta ]
  end

  test "[engineering] Undo of a reset step restores every category it moved" do
    apply("underfunded")
    apply("reset_available")
    @history.undo!
    assert_equal [ 50_000, 35_000 ], figures(@rent)
    assert_equal [ 25_000, 25_000 ], figures(@transport)
    @history.undo!
    assert_equal [ 0, -15_000 ], figures(@rent)
    assert_equal 90_000, rta
  end

  test "[engineering] Undo is refused if a listed category changed after the step" do
    apply("underfunded")
    MonthAssignment.set!(budget: @budget, category: @groceries, month: @month, amount: 1_000, user: @user)
    assert_raises(UndoHistory::Refused) { @history.undo! }
    assert_equal [ 1_000, 1_000 ], figures(@groceries)
  end

  test "[engineering] a stale digest or a missing digest is refused and nothing changes" do
    digest = plan("underfunded").digest
    MonthAssignment.set!(budget: @budget, category: @groceries, month: @month, amount: 1_000, user: @user)
    assert_raises(AutoAssign::Refused) { AutoAssign.apply!(budget: @budget, kind: "underfunded", user: @user, expected_digest: digest, history: @history, month: @month) }
    assert_raises(AutoAssign::Refused) { AutoAssign.apply!(budget: @budget, kind: "underfunded", user: @user, expected_digest: nil, history: @history, month: @month) }
    assert_equal [ 1_000, 1_000 ], figures(@groceries)
    assert_equal [ 0, -15_000 ], figures(@rent)
    assert_equal 0, UndoStep.where(budget: @budget).count
  end

  test "[engineering] an unknown kind is refused" do
    assert_raises(AutoAssign::Refused) { AutoAssign.build(@budget, "average_spent", month: @month) }
  end

  test "[engineering] a failed write rolls the whole step back" do
    original = MonthAssignment.method(:set!)
    calls = 0
    MonthAssignment.define_singleton_method(:set!) do |**args|
      calls += 1
      raise ActiveRecord::StatementInvalid, "boom" if calls == 3
      original.call(**args)
    end
    begin
      assert_raises(ActiveRecord::StatementInvalid) { apply("underfunded") }
    ensure
      MonthAssignment.define_singleton_method(:set!, original)
    end
    assert_equal [ 0, -15_000 ], figures(@rent)
    assert_equal 90_000, rta
    assert_equal 0, UndoStep.where(budget: @budget).count
  end

  def count_queries
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end

  test "[engineering] an overspent category with a non-monthly target needs only its overspend and the target is counted as skipped" do
    @dining.update!(goal_type: "NEED", goal_cadence: 13, goal_cadence_frequency: 1, goal_target: 90_000)
    plan = AutoAssign.build(@budget, "underfunded", month: @month)
    line = plan.lines.find { |l| l.category == @dining }
    assert_equal 5_000, line.delta
    assert_not line.partial
    assert_operator plan.skipped, :>=, 1
    assert_equal 90_000, plan.lines.sum(&:delta)
  end

  test "[engineering] the inspector total from the grid equals the standalone total" do
    grid = PlanGrid.build(@budget, show_hidden: true).first
    assert_equal AutoAssign.underfunded_total(@budget, month: @month), AutoAssign.underfunded_total(@budget, month: @month, grid: grid)
    hidden = @budget.category_groups.create!(name: "Hidden", hidden: true)
    hidden.categories.create!(budget: @budget, name: "Secret")
    grid = PlanGrid.build(@budget, show_hidden: true).first
    assert_equal AutoAssign.underfunded_total(@budget, month: @month), AutoAssign.underfunded_total(@budget, month: @month, grid: grid)
  end

  test "[engineering] the inspector total adds no per-category queries when the grid is passed" do
    grid = PlanGrid.build(@budget, show_hidden: true).first
    small = count_queries { AutoAssign.underfunded_total(@budget, month: @month, grid: grid) }
    group = @budget.category_groups.create!(name: "Extra")
    10.times { |i| group.categories.create!(budget: @budget, name: "Extra #{i}") }
    grid = PlanGrid.build(@budget, show_hidden: true).first
    large = count_queries { AutoAssign.underfunded_total(@budget, month: @month, grid: grid) }
    assert_equal small, large, "queries grew from #{small} to #{large} with ten more categories"
  end

  # Credit card payment underfunding. [reference] card balance -15 with its
  # payment category at 0: Underfunded counted the 15 and funded it last, once
  # Ready to Assign was enough (310 with 285 needed elsewhere). The partial
  # amount is [engineering].
  def owe_on_card(amount)
    @card ||= @budget.accounts.create!(name: "Visa", type: "creditCard", balance: 0)
    # Spending on an unfunded category: the card owes it and the payment category stays at 0.
    uncategorized = @budget.transactions.create!(account: @card, date: @month, amount: -amount, category: nil)
    uncategorized.apply_amounts!(1)
    @card.reload
  end

  def card_category = @budget.categories.find_by!(payment_account_id: @card.id)

  test "[reference] a card owing 15 with its payment category at 0 is funded last, after the targets" do
    owe_on_card(15_000)
    assert_equal(-15_000, @card.balance)
    assert_equal [ 0, 0 ], figures(card_category)
    ready_to(310_000)
    lines = plan("underfunded").lines
    assert_equal "Visa", lines.last.category.name
    assert_equal 15_000, lines.last.delta
    assert_equal 200_000, plan("underfunded").needed
    assert_equal 200_000, AutoAssign.underfunded_total(@budget, month: @month)
    # The plan header reads the same total from the grid it already built.
    assert_equal 200_000, AutoAssign.underfunded_total(@budget, month: @month, grid: PlanGrid.build(@budget, show_hidden: true, month: @month).first)
    apply("underfunded")
    assert_equal [ 15_000, 15_000 ], figures(card_category)
    assert_equal [], plan("underfunded").lines
  end

  test "[reference] with money for only the overspend and targets the card is not listed" do
    owe_on_card(15_000)
    assert_equal [ "Rent", "Dining", "Groceries", "Transport" ], plan("underfunded").lines.map { |l| l.category.name }
    assert_equal 200_000, plan("underfunded").needed
  end

  test "[engineering] the card is funded partly when only some money is left after the other categories" do
    owe_on_card(15_000)
    ready_to(190_000)
    last = plan("underfunded").lines.last
    assert_equal [ "Visa", 5_000, true ], [ last.category.name, last.delta, last.partial ]
  end

  test "[engineering] a payment category that already holds what the card owes is not listed" do
    owe_on_card(15_000)
    ready_to(500_000)
    MonthAssignment.set!(budget: @budget, category: card_category, month: @month, amount: 15_000, user: @user)
    assert_not_includes plan("underfunded").lines.map { |l| l.category.name }, "Visa"
    assert_equal 185_000, plan("underfunded").needed
  end

  test "[engineering] a card with no balance owed or a closed card adds nothing, and the resets leave the card alone" do
    @card = @budget.accounts.create!(name: "Visa", type: "creditCard", balance: 0)
    ready_to(500_000)
    assert_equal 185_000, plan("underfunded").needed
    owe_on_card(15_000)
    @card.update!(closed: true)
    assert_equal 185_000, plan("underfunded").needed
    @card.update!(closed: false)
    apply("underfunded")
    assert_not_includes deltas("reset_available").keys, "Visa"
    assert_not_includes deltas("reset_assigned").keys, "Visa"
  end

  # Weekly and dated targets. [reference] Observed in the reference test plan
  # (nothing assigned): weekly 10 and 120 needed 10 and 120; 200 by next month
  # needed 100 this month and was funded after the weekly ones.
  def add_dated(name, amount, date)
    cat = @rent.category_group.categories.create!(budget: @budget, name: name)
    cat.update!(goal_type: "NEED", goal_target: amount, goal_target_date: date, goal_creation_month: @month)
    cat
  end

  test "[reference] a weekly target needs one week's amount, the same as the monthly fixture's 10 and 120" do
    @groceries.update!(goal_cadence: 2)
    @transport.update!(goal_cadence: 2)
    assert_equal({ "Rent" => 50_000, "Dining" => 5_000, "Groceries" => 10_000, "Transport" => 25_000 }, deltas("underfunded"))
    ready_to(500_000)
    assert_equal 185_000, plan("underfunded").needed
  end

  test "[reference] a dated target needs the target split over the months through the target month, funded after the others" do
    add_dated("Utilities", 200_000, @month.next_month)
    ready_to(300_000)
    lines = plan("underfunded").lines
    assert_equal [ "Rent", "Dining", "Groceries", "Transport", "Utilities" ], lines.map { |l| l.category.name }
    assert_equal 285_000, plan("underfunded").needed
    assert_equal 100_000, lines.last.delta
    ready_to(200_000)
    last = plan("underfunded").lines.last
    assert_equal [ "Utilities", 15_000, true ], [ last.category.name, last.delta, last.partial ]
  end

  test "[engineering] a dated target due this month needs the whole target, a later date splits it, a past date needs nothing" do
    util = add_dated("Utilities", 90_000, @month)
    assert_equal 90_000, MonthlyTarget.auto_need(util, @month)
    util.update!(goal_target_date: @month.next_month.next_month)
    assert_equal 30_000, MonthlyTarget.auto_need(util, @month)
    util.update!(goal_target_date: @month.prev_month)
    assert_equal 0, MonthlyTarget.auto_need(util, @month)
  end

  test "[engineering] a weekly need falls by what is already assigned and never goes below 0" do
    @groceries.update!(goal_cadence: 2)
    MonthAssignment.set!(budget: @budget, category: @groceries, month: @month, amount: 4_000, user: @user)
    assert_equal 6_000, MonthlyTarget.auto_need(@groceries.reload, @month)
    MonthAssignment.set!(budget: @budget, category: @groceries, month: @month, amount: 50_000, user: @user)
    assert_equal 0, MonthlyTarget.auto_need(@groceries.reload, @month)
  end

  test "[reference] a dated target counts what is assigned this month and what carried over from earlier months" do
    util = add_dated("Utilities", 200_000, @month.next_month)
    assert_equal 100_000, MonthlyTarget.auto_need(util, @month)
    MonthAssignment.set!(budget: @budget, category: util, month: @month, amount: 90_000, user: @user)
    assert_equal 10_000, MonthlyTarget.auto_need(util.reload, @month)
    assert_equal 110_000, MonthlyTarget.auto_need(util, @month.next_month)
    MonthAssignment.set!(budget: @budget, category: util, month: @month.next_month, amount: 110_000, user: @user)
    assert_equal 0, MonthlyTarget.auto_need(util.reload, @month.next_month)
    MonthAssignment.set!(budget: @budget, category: util, month: @month.next_month, amount: 150_000, user: @user)
    assert_equal 0, MonthlyTarget.auto_need(util.reload, @month.next_month)
  end

  test "[engineering] a dated target with money carried over feeds Underfunded for the later month" do
    util = add_dated("Utilities", 200_000, @month.next_month)
    MonthAssignment.set!(budget: @budget, category: util, month: @month, amount: 90_000, user: @user)
    later = @month.next_month
    assert_equal 110_000, AutoAssign.send(:underfunded_needs, AutoAssign.send(:rows_for, @budget, later), later).to_h { |row, amt| [ row[:category].name, amt ] }.fetch("Utilities")
  end

  test "[engineering] a weekly target that repeats every N weeks is not built: it is skipped and counted" do
    @groceries.update!(goal_cadence: 2, goal_cadence_frequency: 2)
    assert_not MonthlyTarget.weekly?(@groceries)
    assert_not_includes plan("underfunded").lines.map { |l| l.category.name }, "Groceries"
    assert_equal 1, plan("underfunded").skipped
  end

  test "[engineering] weekly and dated targets are not counted as skipped, but a yearly one is" do
    @groceries.update!(goal_cadence: 2)
    add_dated("Utilities", 200_000, @month.next_month)
    assert_equal 0, plan("underfunded").skipped
    @transport.update!(goal_cadence: 13)
    assert_equal 1, plan("underfunded").skipped
  end

  test "[engineering] two cards are each funded last in plan order, and each only up to what it owes" do
    owe_on_card(15_000)
    first = @card
    @card = nil
    @card = @budget.accounts.create!(name: "Amex", type: "creditCard", balance: 0)
    owe_on_card(8_000)
    second = @card
    ready_to(500_000)
    lines = plan("underfunded").lines
    assert_equal [ "Rent", "Dining", "Groceries", "Transport", "Visa", "Amex" ], lines.map { |l| l.category.name }
    assert_equal [ 15_000, 8_000 ], lines.last(2).map(&:delta)
    assert_equal 208_000, plan("underfunded").needed
    apply("underfunded")
    assert_equal [ 15_000, 15_000 ], figures(@budget.categories.find_by!(payment_account_id: first.id))
    assert_equal [ 8_000, 8_000 ], figures(@budget.categories.find_by!(payment_account_id: second.id))
    assert_equal [], plan("underfunded").lines
  end

  test "[engineering] with two cards and little money the second card is funded partly after the first is full" do
    owe_on_card(15_000)
    @card = @budget.accounts.create!(name: "Amex", type: "creditCard", balance: 0)
    owe_on_card(8_000)
    ready_to(205_000)
    last = plan("underfunded").lines.last(2)
    assert_equal [ [ "Visa", 15_000, false ], [ "Amex", 5_000, true ] ], last.map { |l| [ l.category.name, l.delta, l.partial ] }
  end
end
