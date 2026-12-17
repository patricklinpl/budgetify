require "test_helper"

# Quick assign for one category (#409). [reference] = fixtures/undocumented/
# assignments/quick_assign/*.json. [engineering] = our choices. Synthetic data,
# the clock fixed because the labels and rows name months.
class QuickAssignTest < ActionDispatch::IntegrationTest
  PLAN_PAGE_QUERIES = 89 # counted on main with this test's data, before the link was added
  setup do
    travel_to Date.new(2027, 1, 15)
    @user = User.create!(email_address: "quick@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Quick plan")
    @january = Date.current.beginning_of_month
    @december = @january.prev_month
    @token = @january.strftime("%Y-%m")
    @next_token = @january.next_month.strftime("%Y-%m")
    @checking = Account.open!(budget: @budget, attributes: { "name" => "Checking", "type" => "checking", "balance" => 0 })
    @inflow = @budget.categories.not_deleted.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
    @groceries = @budget.categories.find_by!(name: "Groceries")
    @dining = @budget.categories.find_by!(name: "Dining out")
    @writer = TransactionWriter.new(@budget)
    add(@inflow, 1_000_000, @december + 1)
    # [reference] December: assigned 100.00, spent 40.00; January: assigned 0.00, available 60.00, Ready to Assign 900.00.
    assign(@groceries, @december, 100_000)
    add(@groceries, -40_000, @december + 5)
  end

  def add(category, amount, date)
    @writer.persist_new!(@writer.build("account_id" => @checking.public_id, "date" => date.iso8601, "amount" => amount,
      "category_id" => category.public_id, "payee_name" => "P"))
  end

  def assign(category, month, amount) = MonthAssignment.set!(budget: @budget, category: category, month: month, amount: amount, user: @user)

  def row(category, month = @january) = MonthCategory.find_by(category_id: category.id, month: month)
  def figures(category, month = @january) = [ row(category, month)&.budgeted.to_i, row(category, month)&.activity.to_i, QuickAssign.overview(@budget, category, month).available ]
  def rta(month = @january) = ReadyToAssign.for(@budget, month).total
  def option(category, key, month = @january) = QuickAssign.options(@budget, category, month).find { |o| o.key == key }
  def keys(category, month = @january) = QuickAssign.options(@budget, category, month).map(&:key)

  def everything
    [ MonthCategory.order(:id).map { |m| m.attributes.slice("category_id", "month", "budgeted", "activity") }, @checking.reload.balance ]
  end

  def quick(category, key, month: @token, expected: :shown)
    expected = option(category, key, Date.iso8601("#{month}-01"))&.assigned if expected == :shown
    post quick_assign_confirm_users_budget_category_path(@budget.public_id, category.public_id),
      params: { month: month, option: key, expected_assigned: expected }.compact
  end

  def undo_redo
    post users_budget_undo_path(@budget.public_id)
    post users_budget_redo_path(@budget.public_id)
  end

  # [reference] one row per fixture: Assigned, Available, Ready to Assign after the click.
  {
    "assigned_last_month" => [ 100_000, 160_000, 800_000 ],
    "spent_last_month" => [ 40_000, 100_000, 860_000 ],
    "average_assigned" => [ 100_000, 160_000, 800_000 ],
    "average_spent" => [ 40_000, 100_000, 860_000 ],
    "reset_available" => [ -60_000, 0, 960_000 ]
  }.each do |key, (assigned, available, ready)|
    test "[reference] #{key} gives Assigned #{assigned}, Available #{available}, Ready to Assign #{ready}; Undo and Redo walk it" do
      assert_equal [ [ 0, 0, 60_000 ], 900_000 ], [ figures(@groceries), rta ]
      others = figures(@dining)
      before = everything
      steps = UndoStep.count
      movements = @budget.money_movements.count

      get quick_assign_users_budget_category_path(@budget.public_id, @groceries.public_id, month: @token)
      assert_response :success
      assert_select "h1", text: "Quick assign: Groceries"
      quick(@groceries, key)
      assert_redirected_to users_budget_path(@budget.public_id)
      follow_redirect!
      assert_select "body", text: /Groceries assigned/
      assert_equal [ assigned, available, ready ], [ row(@groceries).budgeted, figures(@groceries).last, rta ]
      assert_equal movements + 1, @budget.money_movements.count
      assert_equal steps + 1, UndoStep.count
      assert_equal others, figures(@dining)
      assert_equal before.last, @checking.reload.balance
      after = everything

      post users_budget_undo_path(@budget.public_id)
      assert_equal [ 0, 60_000, 900_000 ], [ row(@groceries)&.budgeted.to_i, figures(@groceries).last, rta ]
      assert_equal before.last, @checking.reload.balance
      assert_equal others, figures(@dining)
      post users_budget_redo_path(@budget.public_id)
      assert_equal [ assigned, available, ready ], [ row(@groceries).budgeted, figures(@groceries).last, rta ]
      assert_equal after, everything
    end
  end

  test "[reference] Reset Assigned Amount from 25.00 / 85.00 / 875.00 gives 0.00 / 60.00 / 900.00" do
    assign(@groceries, @january, 25_000)
    assert_equal [ 25_000, 85_000, 875_000 ], [ figures(@groceries)[0], figures(@groceries)[2], rta ]
    quick(@groceries, "reset_assigned")
    assert_equal [ 0, 60_000, 900_000 ], [ row(@groceries).budgeted, figures(@groceries)[2], rta ]
    undo_redo
    assert_equal [ 0, 60_000, 900_000 ], [ row(@groceries).budgeted, figures(@groceries)[2], rta ]
  end

  test "[reference] Underfunded on a monthly 200.00 target adds 200.00 (December, Ready to Assign 1,000.00 -> 800.00)" do
    travel_to Date.new(2026, 12, 15)
    vacation = @budget.category_groups.first.categories.create!(budget: @budget, name: "Vacation")
    MonthlyTarget.set!(vacation.reload, 200_000, month: @december)
    ready = rta(@december)
    assert_equal 200_000, option(vacation, "underfunded", @december).amount
    quick(vacation, "underfunded", month: @december.strftime("%Y-%m"))
    assert_equal [ 200_000, 200_000, ready - 200_000 ], [ row(vacation, @december).budgeted, figures(vacation, @december)[2], rta(@december) ]
    undo_redo
    assert_equal [ 200_000, ready - 200_000 ], [ row(vacation, @december).budgeted, rta(@december) ]
  end

  test "each button shows its amount, and the page lists them in order" do
    get quick_assign_users_budget_category_path(@budget.public_id, @groceries.public_id, month: @token)
    assert_select ".quick-assign__figure", text: /Ready to Assign\s*\$900\.00/
    assert_select ".quick-assign__button", text: /Assigned Last Month\s*\$100\.00/
    assert_select ".quick-assign__button", text: /Spent Last Month\s*\$40\.00/
    assert_select ".quick-assign__button", text: /Reset Available Amount\s*-\$60\.00/
    assert_select ".quick-assign__button .money", minimum: 6
    assert_equal %w[assigned_last_month spent_last_month average_assigned average_spent reset_available reset_assigned], keys(@groceries)
    assert_select ".quick-assign__button[disabled]", text: /Reset Assigned Amount/
  end

  test "Underfunded is not offered without a target, or when nothing is missing" do
    refute_includes keys(@groceries), "underfunded"
    MonthlyTarget.set!(@dining.reload, 50_000, month: @january)
    assert_equal 50_000, option(@dining, "underfunded").amount
    assign(@dining, @january, 50_000)
    refute_includes keys(@dining), "underfunded"
  end

  test "an overspent category is offered Underfunded for its overspend, with and without a target" do
    add(@dining, -30_000, @january + 1)
    assert_equal 30_000, option(@dining, "underfunded").amount
    MonthlyTarget.set!(@dining.reload, 50_000, month: @january)
    assert_equal 50_000, option(@dining, "underfunded").amount, "the larger of the overspend and the target"
    quick(@dining, "underfunded")
    assert_equal [ 50_000, 20_000 ], [ row(@dining).budgeted, figures(@dining).last ]
  end

  test "Underfunded adds at most Ready to Assign and says so; with Ready to Assign negative it is disabled at 0.00" do
    MonthlyTarget.set!(@dining.reload, 2_000_000, month: @january)
    underfunded = option(@dining, "underfunded")
    assert_equal [ 900_000, true, 2_000_000 ], [ underfunded.amount, underfunded.partial, underfunded.needed ]
    get quick_assign_users_budget_category_path(@budget.public_id, @dining.public_id, month: @token)
    assert_select ".quick-assign__button", text: /Underfunded \(all that Ready to Assign has\)\s*\$900\.00/
    assign(@groceries, @january, 1_000_000)
    assert_operator rta, :<, 0
    negative = option(@dining, "underfunded")
    assert_equal [ 0, true ], [ negative.amount, negative.disabled ]
    before = everything
    steps = UndoStep.count
    quick(@dining, "underfunded")
    assert_equal before, everything
    assert_equal steps, UndoStep.count
  end

  test "Assigned Last Month and the averages SET Assigned; they do not add" do
    assign(@groceries, @january, 7_000)
    quick(@groceries, "assigned_last_month")
    assert_equal 100_000, row(@groceries).budgeted
  end

  test "averages count a gap month as zero and stop at 12 months" do
    # Assigned 20.00 in October, nothing in November, 40.00 in December: (20 + 0 + 40) / 3 = 20.00.
    assign(@groceries, @december, 40_000)
    assign(@groceries, @january << 3, 20_000)
    assert_equal 20_000, option(@groceries, "average_assigned").amount
    # 13 months back is outside the window.
    assign(@dining, @january << 13, 900_000)
    assert_equal 0, option(@dining, "average_assigned").amount
    assign(@dining, @january << 12, 120_000)
    assert_equal 10_000, option(@dining, "average_assigned").amount, "120.00 over the 12 months from the first one with money"
  end

  test "a refund month gives no Spent Last Month or Average Spent button; 0.00 is offered and sets 0.00" do
    add(@dining, 25_000, @december + 3)
    assert_equal [ true, true ], [ keys(@dining).exclude?("spent_last_month"), keys(@dining).exclude?("average_spent") ]
    assign(@dining, @january, 5_000)
    zero = QuickAssign.options(@budget, @budget.categories.find_by!(name: "Rent/Mortgage"), @january).find { |o| o.key == "spent_last_month" }
    assert_equal [ 0, true ], [ zero.amount, zero.disabled ], "0.00 is offered; disabled only because Assigned is already 0.00"
    assign(@groceries, @january, 5_000)
    quick(@groceries, "average_spent")
    assert_equal 40_000, row(@groceries).budgeted
  end

  test "a button that changes nothing is disabled, and submitted anyway writes nothing and records no step" do
    quick(@groceries, "assigned_last_month")
    assert option(@groceries, "assigned_last_month").disabled
    before = everything
    steps, movements = UndoStep.count, @budget.money_movements.count
    quick(@groceries, "assigned_last_month")
    assert_redirected_to users_budget_path(@budget.public_id)
    assert_match(/Nothing was changed/, flash[:alert])
    assert_equal [ before, steps, movements ], [ everything, UndoStep.count, @budget.money_movements.count ]
  end

  test "a stale form is refused: the amounts changed after the page was opened" do
    shown = option(@groceries, "assigned_last_month").assigned
    assign(@groceries, @december, 150_000)
    before = everything
    steps = UndoStep.count
    quick(@groceries, "assigned_last_month", expected: shown)
    assert_response :unprocessable_entity
    assert_select "[role=alert]", text: /Nothing was changed: the amounts changed after this page was opened\. Review them and try again\./
    assert_equal [ before, steps ], [ everything, UndoStep.count ]
  end

  test "a missing or unreadable expected amount, and an unknown button, are refused" do
    before = everything
    [ { expected: nil }, { expected: "abc" } ].each { |extra| quick(@groceries, "assigned_last_month", **extra) }
    quick(@groceries, "nonsense", expected: 1)
    assert_equal before, everything
  end

  test "a double submit writes once" do
    steps = UndoStep.count
    2.times { quick(@groceries, "reset_available", expected: -60_000) }
    assert_equal [ -60_000, steps + 1 ], [ row(@groceries).budgeted, UndoStep.count ]
    assert_equal 960_000, rta
    2.times { quick(@dining, "underfunded", expected: 1) }
    assert_equal steps + 1, UndoStep.count
  end

  test "the month changing between opening and submitting redirects with 'The month changed'" do
    get quick_assign_users_budget_category_path(@budget.public_id, @groceries.public_id, month: @next_token)
    assert_response :success
    travel_to Date.new(2027, 3, 2)
    before = everything
    quick(@groceries, "reset_assigned", month: @next_token, expected: 0)
    assert_redirected_to users_budget_path(@budget.public_id)
    assert_match(/The month changed/, flash[:alert])
    get quick_assign_users_budget_category_path(@budget.public_id, @groceries.public_id, month: @next_token)
    assert_redirected_to users_budget_path(@budget.public_id)
    assert_equal before, everything
  end

  test "months: current and next only; malformed is a 404, a later month redirects" do
    get quick_assign_users_budget_category_path(@budget.public_id, @groceries.public_id, month: "2027-13")
    assert_response :not_found
    get quick_assign_users_budget_category_path(@budget.public_id, @groceries.public_id, month: "2027-03")
    assert_redirected_to users_budget_path(@budget.public_id)
    get quick_assign_users_budget_category_path(@budget.public_id, @groceries.public_id, month: "2026-12")
    assert_redirected_to users_budget_path(@budget.public_id)
    get quick_assign_users_budget_category_path(@budget.public_id, @groceries.public_id, month: [ "2027-01" ])
    assert_response :not_found
  end

  test "next month: the buttons set next month's Assigned, return to its page, and Undo restores it" do
    get quick_assign_users_budget_category_path(@budget.public_id, @groceries.public_id, month: @next_token)
    assert_select "h1", text: "Quick assign: Groceries"
    next_month = @january.next_month
    assert_equal 0, option(@groceries, "assigned_last_month", next_month).amount
    assign(@groceries, @january, 30_000)
    assert_equal 30_000, option(@groceries, "assigned_last_month", next_month).amount
    ready = [ rta(@january), rta(next_month) ]
    quick(@groceries, "assigned_last_month", month: @next_token)
    assert_redirected_to users_budget_path(@budget.public_id, month: @next_token)
    assert_equal 30_000, row(@groceries, next_month).budgeted
    assert_equal ready.map { |r| r - 30_000 }, [ rta(@january), rta(next_month) ], "this month's and next month's Ready to Assign both drop"
    post users_budget_undo_path(@budget.public_id)
    assert_equal ready, [ rta(@january), rta(next_month) ]
  end

  test "next month's Underfunded: monthly targets are offered, Refill and repeating-by-date targets are not [engineering]" do
    MonthlyTarget.set!(@dining.reload, 40_000, month: @january)
    assert_equal 40_000, option(@dining, "underfunded", @january.next_month).amount
    MonthlyTarget.clear!(@dining.reload)
    MonthlyTarget.set!(@dining.reload, 40_000, month: @january, refill: true)
    refute_includes keys(@dining, @january.next_month), "underfunded"
    assert_includes keys(@dining), "underfunded"
  end

  test "the notice names the resulting Assigned, also when Underfunded adds to it" do
    MonthlyTarget.set!(@dining.reload, 50_000, month: @january)
    assign(@dining, @january, 20_000)
    assert_equal 30_000, option(@dining, "underfunded").amount
    quick(@dining, "underfunded")
    assert_equal 50_000, row(@dining).budgeted
    follow_redirect!
    assert_select "body", text: /Dining out assigned \$50\.00/
  end

  test "an average that is not a whole cent is rounded, shown and stored as one [engineering]" do
    fresh = @budget.categories.find_by!(name: "Entertainment")
    assign(fresh, @january << 3, 100_000)
    add(fresh, -50_000, (@january << 3) + 2)
    assert_equal 33_330, option(fresh, "average_assigned").amount
    assert_equal 16_670, option(fresh, "average_spent").amount
    quick(fresh, "average_assigned")
    assert_equal 33_330, row(fresh).budgeted
  end

  test "the exact average is rounded once, not to a milliunit first" do
    { "Entertainment" => [ 1_600, 150 ], "Vacation" => [ 160, 10 ], "Utilities" => [ 1_650, 150 ] }.each do |name, (total, average)|
      fresh = @budget.categories.find_by!(name: name)
      assign(fresh, @january << 11, total)
      # 1.60 / 11 = 0.14545..., 0.16 / 11 = 0.014545..., 1.65 / 11 = 0.15
      assert_equal average, option(fresh, "average_assigned").amount, name
    end
  end

  test "next month's Underfunded for an overspent Refill category says that the target is left out [engineering]" do
    february = @january.next_month
    MonthlyTarget.set!(@dining.reload, 200_000, month: @january, refill: true)
    assign(@dining, february, -30_000)
    assert_equal 30_000, option(@dining, "underfunded", february).amount
    get quick_assign_users_budget_category_path(@budget.public_id, @dining.public_id, month: @next_token)
    assert_select ".quick-assign__note", text: /Covers the overspending only/
    get quick_assign_users_budget_category_path(@budget.public_id, @groceries.public_id, month: @next_token)
    assert_select ".quick-assign__note", count: 0
  end

  test "Underfunded with nothing left in Ready to Assign says so" do
    MonthlyTarget.set!(@dining.reload, 50_000, month: @january)
    assign(@groceries, @january, 900_000)
    assert option(@dining, "underfunded").disabled
    steps = UndoStep.count
    quick(@dining, "underfunded")
    assert_equal "There is nothing left in Ready to Assign. Nothing was changed.", flash[:alert]
    assert_equal steps, UndoStep.count
  end

  test "a card payment row has no Edit, Target or Quick assign link: those pages do not exist for it" do
    card = Account.open!(budget: @budget, attributes: { "name" => "Card", "type" => "creditCard", "balance" => 0 })
    payment = @budget.categories.find_by!(payment_account_id: card.id)
    get users_budget_path(@budget.public_id)
    assert_select "a[href*='#{@dining.public_id}']", minimum: 3
    assert_select "a[href*='#{payment.public_id}']", count: 0
    [ edit_users_budget_category_path(@budget.public_id, payment.public_id), target_users_budget_category_path(@budget.public_id, payment.public_id) ].each do |path|
      get path
      assert_response :not_found
    end
  end

  test "the same categories as the Assigned editor: hidden is allowed; payment, internal, deleted and other users' are 404" do
    @dining.update!(hidden: true)
    get quick_assign_users_budget_category_path(@budget.public_id, @dining.public_id, month: @token)
    assert_response :success
    card = Account.open!(budget: @budget, attributes: { "name" => "Card", "type" => "creditCard", "balance" => 0 })
    payment = @budget.categories.find_by!(payment_account_id: card.id)
    [ payment, @inflow ].each do |category|
      get quick_assign_users_budget_category_path(@budget.public_id, category.public_id, month: @token)
      assert_response :not_found
      quick(category, "reset_assigned", expected: 0)
      assert_response :not_found
    end
    gone = @budget.categories.find_by!(name: "Rent/Mortgage")
    gone.update!(deleted: true)
    get quick_assign_users_budget_category_path(@budget.public_id, gone.public_id, month: @token)
    assert_response :not_found

    other = User.create!(email_address: "other-quick@example.com", password: "password123")
    other_plan = PlanLifecycle.create_plan(other, name: "Other")
    theirs = other_plan.categories.find_by!(name: "Groceries")
    before = everything
    get quick_assign_users_budget_category_path(other_plan.public_id, theirs.public_id, month: @token)
    assert_response :not_found
    post quick_assign_confirm_users_budget_category_path(other_plan.public_id, theirs.public_id), params: { month: @token, option: "reset_assigned", expected_assigned: 0 }
    assert_response :not_found
    post quick_assign_confirm_users_budget_category_path(@budget.public_id, theirs.public_id), params: { month: @token, option: "reset_assigned", expected_assigned: 0 }
    assert_response :not_found
    assert_equal before, everything
    assert_equal 0, MonthCategory.where(category_id: theirs.id).count
  end

  test "Assigned total, Available and Ready to Assign move by exactly the same amount" do
    assign(@dining, @january, 10_000)
    totals = -> { [ MonthCategory.where(month: @january).sum(:budgeted), QuickAssign.overview(@budget, @groceries, @january).available + QuickAssign.overview(@budget, @dining, @january).available, rta ] }
    assigned0, available0, ready0 = totals.call
    quick(@groceries, "assigned_last_month")
    assigned1, available1, ready1 = totals.call
    assert_equal [ 100_000, 100_000, -100_000 ], [ assigned1 - assigned0, available1 - available0, ready1 - ready0 ]
  end

  test "the plan page and next month's page link to the page; the plan page's query count is unchanged by it" do
    get users_budget_path(@budget.public_id)
    assert_select "a[aria-label='Quick assign for Groceries'][href=?]", quick_assign_users_budget_category_path(@budget.public_id, @groceries.public_id)
    get users_budget_path(@budget.public_id, month: @next_token)
    assert_select "a[aria-label='Quick assign for Groceries'][href=?]", quick_assign_users_budget_category_path(@budget.public_id, @groceries.public_id, month: @next_token)
    assert_select "a[aria-label='Quick assign for Card']", count: 0
    get users_budget_path(@budget.public_id)
    queries = 0
    counter = ->(*, payload) { queries += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get users_budget_path(@budget.public_id) }
    assert_operator queries, :<=, PLAN_PAGE_QUERIES, "the plan page's query count is what it was on main: the link is a path from ids already loaded"
  end
end
