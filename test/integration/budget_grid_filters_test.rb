require "test_helper"

# #59 VIEW-FILTER-01 and #58 TARGET-02.
# [reference] Only the four pinned vector observations: Money Available includes
# a category with money available and a source category (both above zero) and
# excludes a zero category and a negative one; Overspent lists only the negative one.
# [engineering] Everything else is this app's own choice, not shown parity: the
# strict >0 / <0 predicates beyond those vectors (including credit and payment
# categories, which use the same sign test), group totals summed over the shown
# rows (scoped group and global sidebar totals are not re-scoped), empty groups
# dropped, an unknown filter meaning All, hidden counts reported, the filter and
# the hidden-categories toggle composing, nothing written, other plans not
# reachable. Underfunded uses supported plan needs; Overfunded uses the bounded monthly target case. Snoozed lists current-month snoozed
# categories [reference]. Synthetic data.
class BudgetGridFiltersTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(email_address: "filters@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Filter plan")
    @account = Account.open!(budget: @budget, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    # The plan starts with seeded categories; only the three below are under test.
    @budget.categories.where(internal: false).update_all(deleted: true)
    @budget.category_groups.where(internal: false).update_all(deleted: true)
    needs = @budget.category_groups.create!(name: "Needs")
    wants = @budget.category_groups.create!(name: "Wants")
    @groceries = needs.categories.create!(budget: @budget, name: "Groceries")
    @dining = needs.categories.create!(budget: @budget, name: "Dining")
    @loan = wants.categories.create!(budget: @budget, name: "Loan")
    month = Date.current.beginning_of_month
    MonthAssignment.set!(budget: @budget, category: @dining, month: month, amount: 10_000, user: @user)
    writer = TransactionWriter.new(@budget)
    writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601, "amount" => -30_000,
      "payee_name" => "Lender", "category_id" => @loan.public_id, "cleared" => "uncleared"))
  end

  def names = css_select("tr.data-table__row .budget-grid__label").map { |cell| cell.text.strip }
  def groups = css_select("tr.data-table__group .budget-grid__name").map { |cell| cell.text.strip }

  test "All lists every category and six filter links when one category is overspent" do
    get users_budget_path(@budget.public_id)
    assert_equal %w[Dining Groceries Loan], names.sort
    assert_select ".shell-chip--active", text: "All"
    assert_select "a.shell-chip", count: 6
    assert_select "a.shell-chip", text: "1 Overspent", count: 1
    assert_select "button.shell-chip[disabled]", count: 0
    assert_select "p[role=status]", text: /hidden by the/, count: 0
  end

  test "a direct Overspent filter remains empty and All reachable when none is overspent" do
    MonthAssignment.set!(budget: @budget, category: @loan, month: Date.current.beginning_of_month, amount: 30_000, user: @user)
    get users_budget_path(@budget.public_id, filter: "overspent")
    assert_empty names
    assert_select "a.shell-chip", text: /Overspent/, count: 0
    assert_select "a.shell-chip[href=?]", users_budget_path(@budget.public_id), text: "All"
    assert_select "p", text: "No categories match this filter."
    get users_budget_path(@budget.public_id)
    assert_equal %w[Dining Groceries Loan], names.sort
    assert_select "a.shell-chip--active", text: "All"
    assert_select "a.shell-chip", text: /Overspent/, count: 0
  end

  test "custom view and Show Hidden retain the previous Overspent link" do
    view = @budget.saved_views.create!(name: "Only Groceries")
    view.saved_view_categories.create!(category: @groceries)
    [ { view: view.public_id }, { hidden: 1 } ].each do |params|
      get users_budget_path(@budget.public_id, params)
      assert_select "a.shell-chip[href=?]", users_budget_path(@budget.public_id, params.merge(filter: "overspent")), text: "Overspent"
    end
  end

  test "Snoozed lists only current-month snoozed targets and unsnoozing removes the row" do
    month = Date.current.beginning_of_month
    [ @dining, @groceries, @loan ].each { |cat| cat.update!(goal_type: "NEED", goal_target: 200_000) }
    MonthlyTarget.snooze!(@dining, month: month, snoozed: true)
    @groceries.month_categories.create!(month: month.next_month, snoozed: true)
    removed = @dining.category_group.categories.create!(budget: @budget, name: "No remaining target")
    removed.month_categories.create!(month: month, snoozed: true)

    assert_no_changes -> { @budget.reload.knowledge } do
      get users_budget_path(@budget.public_id, filter: "snoozed")
    end
    assert_equal %w[Dining], names
    assert_select "a.shell-chip[aria-current=true]", text: "Snoozed"
    assert_select "p[role=status]", text: /3 categories hidden by the Snoozed filter/

    MonthlyTarget.snooze!(@dining, month: month, snoozed: false)
    get users_budget_path(@budget.public_id, filter: "snoozed")
    assert_empty names
    assert_select "p", text: "No categories match this filter."
  end

  test "Underfunded matches an unmet target and targetless overspending independently of Ready to Assign" do
    month = Date.current.beginning_of_month
    MonthlyTarget.set!(@groceries, 200_000, month: month)
    hidden = @groceries.category_group.categories.create!(budget: @budget, name: "Hidden target", hidden: true)
    MonthlyTarget.set!(hidden, 100_000, month: month)
    MonthAssignment.set!(budget: @budget, category: @dining, month: month, amount: 100_000, user: @user)
    before = [ @budget.reload.knowledge, @budget.categories.count, MonthCategory.order(:id).map(&:attributes), MoneyMovement.count, UndoStep.count ]
    get users_budget_path(@budget.public_id, filter: "underfunded", hidden: 1)
    assert_equal %w[Groceries Loan], names.sort
    assert_select "a.shell-chip[aria-current=true]", text: "Underfunded"
    assert_select ".shell-pill-label", text: "All Money Assigned"
    assert_select "p[role=status] a[href=?]", users_budget_path(@budget.public_id, hidden: 1), text: "View All"
    assert_equal before, [ @budget.reload.knowledge, @budget.categories.count, MonthCategory.order(:id).map(&:attributes), MoneyMovement.count, UndoStep.count ]

    view = SavedView.create_for(@budget, name: "Needs only", category_public_ids: [ @groceries.public_id, @dining.public_id ])
    get users_budget_path(@budget.public_id, filter: "underfunded", view: view.public_id)
    assert_equal %w[Groceries], names
    assert_select "p[role=status] a[href=?]", users_budget_path(@budget.public_id, view: view.public_id), text: "View All"

    MonthlyTarget.snooze!(@groceries, month: month, snoozed: true)
    get users_budget_path(@budget.public_id, filter: "underfunded")
    assert_equal %w[Loan], names
  end

  test "Underfunded includes an open card payment shortfall and excludes the fully covered card" do
    month = Date.current.beginning_of_month
    short_card = Account.open!(budget: @budget, attributes: { "name" => "Short Visa", "type" => "creditCard", "balance" => -30_000 })
    covered_card = Account.open!(budget: @budget, attributes: { "name" => "Covered Mastercard", "type" => "creditCard", "balance" => -20_000 })
    MonthAssignment.set!(budget: @budget, category: short_card.payment_category, month: month, amount: 10_000, user: @user)
    MonthAssignment.set!(budget: @budget, category: covered_card.payment_category, month: month, amount: 20_000, user: @user)
    get users_budget_path(@budget.public_id, filter: "underfunded")
    assert_includes names, short_card.payment_category.name
    assert_not_includes names, covered_card.payment_category.name
    assert_includes names, @loan.name
  end

  test "Underfunded shows a one-time current-month bill below its Available threshold but not after entry" do
    travel_to Date.current.beginning_of_month + 14 do
      month = Date.current.beginning_of_month
      later = @groceries.category_group.categories.create!(budget: @budget, name: "Next month bill")
      bill = schedule_for(@groceries, on: Date.current + 7)
      future = schedule_for(later, on: month.next_month + 1)
      route = users_budget_path(@budget.public_id, filter: "underfunded")
      auto_total = AutoAssign.underfunded_total(@budget, month: month)
      assert_equal 30_000, auto_total
      [ [ 0, true ], [ 24_990, true ], [ 25_000, false ], [ 25_010, false ] ].each do |amount, included|
        MonthAssignment.set!(budget: @budget, category: @groceries, month: month, amount: amount, user: @user)
        before = [ @budget.reload.knowledge, Transaction.count, ScheduledTransaction.order(:id).map(&:attributes), MonthCategory.order(:id).map(&:attributes), MoneyMovement.count, UndoStep.count ]
        get route
        assert_response :success
        assert_equal (included ? %w[Groceries Loan] : %w[Loan]), names.sort
        assert_select "p[data-underfunded-scope]", text: /Auto-Assign still exclude scheduled-only shortfalls/
        assert_select "[aria-labelledby='shell-auto-title'] li", text: /Underfunded\s*\$30\.00/
        assert_equal before, [ @budget.reload.knowledge, Transaction.count, ScheduledTransaction.order(:id).map(&:attributes), MonthCategory.order(:id).map(&:attributes), MoneyMovement.count, UndoStep.count ]
      end

      MonthAssignment.set!(budget: @budget, category: @groceries, month: month, amount: 25_000, user: @user)
      posted = ScheduledEntry.new(@budget).enter_now!(bill)
      assert_equal [ Date.current, -25_000, @groceries.id ], [ posted.date, posted.amount, posted.category_id ]
      assert bill.reload.deleted?
      assert_not future.reload.deleted?
      get route
      assert_equal %w[Loan], names
      assert_equal 0, CategorySerializer.as_json(@groceries, month: month).fetch(:balance)
      assert_equal auto_total, AutoAssign.underfunded_total(@budget, month: month)
    end
  end

  test "the bounded schedule predicate does not infer recurrence, credit, split, transfer, or other combinations" do
    travel_to Date.current.beginning_of_month + 14 do
      month = Date.current.beginning_of_month
      due = Date.current + 7
      cats = %w[Recurring Credit Transfer Split Multiple Carry Target Hidden].to_h do |name|
        [ name, @groceries.category_group.categories.create!(budget: @budget, name: name, hidden: name == "Hidden") ]
      end
      credit = @budget.accounts.create!(name: "Test Credit", type: "creditCard")
      savings = @budget.accounts.create!(name: "Test Savings", type: "savings")
      schedule_for(cats.fetch("Recurring"), on: due, frequency: "monthly")
      schedule_for(cats.fetch("Credit"), on: due, account: credit)
      schedule_for(cats.fetch("Transfer"), on: due, transfer_account: savings)
      schedule_for(cats.fetch("Split"), on: due).scheduled_sub_transactions.create!(category: @groceries, amount: -25_000)
      schedule_for(cats.fetch("Multiple"), on: due)
      schedule_for(cats.fetch("Multiple"), on: due + 2)
      schedule_for(cats.fetch("Carry"), on: due)
      cats.fetch("Carry").month_categories.create!(month: month.prev_month, budgeted: 10_000)
      schedule_for(cats.fetch("Target"), on: due)
      MonthlyTarget.set!(cats.fetch("Target"), 10_000, month: month)
      MonthAssignment.set!(budget: @budget, category: cats.fetch("Target"), month: month, amount: 10_000, user: @user)
      schedule_for(cats.fetch("Hidden"), on: due)
      get users_budget_path(@budget.public_id, filter: "underfunded", hidden: 1)
      assert_equal %w[Loan], names
    end
  end

  test "Overfunded includes only the observed above-target amount, not at, below, or targetless cash" do
    month = Date.current.beginning_of_month
    below, exact, above, no_target = [ "Below", "Exact", "Above", "No target" ].map { |name| @groceries.category_group.categories.create!(budget: @budget, name: name) }
    [ [ below, 99_990 ], [ exact, 100_000 ], [ above, 100_010 ], [ no_target, 150_000 ] ].each do |category, amount|
      MonthlyTarget.set!(category, 100_000, month: month) unless category == no_target
      category.month_categories.create!(month: month, budgeted: amount)
    end
    before = [ @budget.reload.knowledge, MonthCategory.order(:id).map(&:attributes), Transaction.count, MoneyMovement.count, UndoStep.count ]
    get users_budget_path(@budget.public_id, filter: "overfunded")
    assert_response :success
    assert_equal %w[Above], names
    assert_select "a.shell-chip[aria-current=true]", text: "Overfunded"
    assert_select "p[data-overfunded-scope]", text: /without carryover, activity, or scheduled transactions/
    assert_select "p[role=status] a[href=?]", users_budget_path(@budget.public_id), text: "View All"
    assert_equal before, [ @budget.reload.knowledge, MonthCategory.order(:id).map(&:attributes), Transaction.count, MoneyMovement.count, UndoStep.count ]

    above.month_categories.find_by!(month: month).update!(budgeted: 100_000)
    get users_budget_path(@budget.public_id, filter: "overfunded")
    assert_empty names
    assert_select "p", text: "This view has no categories."
  end

  test "Overfunded does not interpret unverified target modes, history or schedule combinations" do
    month = Date.current.beginning_of_month
    vacation, snoozed, carried, active, scheduled, split, hidden = %w[Refill Snoozed Carried Active Scheduled Split Hidden].map do |name|
      @groceries.category_group.categories.create!(budget: @budget, name: name, hidden: name == "Hidden")
    end
    [ vacation, snoozed, carried, active, scheduled, split, hidden ].each do |category|
      MonthlyTarget.set!(category, 100_000, month: month, refill: category == vacation)
      category.month_categories.create!(month: month, budgeted: 100_010, activity: category == active ? -50_000 : 0)
    end
    MonthlyTarget.snooze!(snoozed, month: month, snoozed: true)
    carried.month_categories.create!(month: month.prev_month, budgeted: 10_000)
    due = month.next_month.beginning_of_month
    @budget.scheduled_transactions.create!(account: @account, category: scheduled, date_first: due, date_next: due, frequency: "never", amount: -150_000)
    split_schedule = @budget.scheduled_transactions.create!(account: @account, date_first: due, date_next: due, frequency: "never", amount: -150_000)
    split_schedule.scheduled_sub_transactions.create!(category: split, amount: -150_000)
    get users_budget_path(@budget.public_id, filter: "overfunded", hidden: 1)
    assert_response :success
    assert_empty names
  end

  test "Money Available lists only categories with a positive available amount" do
    get users_budget_path(@budget.public_id, filter: "money_available")
    assert_equal %w[Dining], names
    assert_equal 1, groups.size
    assert_match(/Needs/, groups.first)
    assert_select "p[role=status]", text: /2 categories hidden by the Money Available filter/
    assert_select "a.shell-chip[aria-current=true]", text: "Money Available"
  end

  test "Overspent lists only the negative category and drops the empty group" do
    get users_budget_path(@budget.public_id, filter: "overspent")
    assert_equal %w[Loan], names
    assert_equal 1, groups.size
    assert_select "p[role=status]", text: /2 categories hidden by the Overspent filter/
  end

  test "a filtered group's totals are summed over its shown rows" do
    get users_budget_path(@budget.public_id, filter: "money_available")
    assert_select "tr.data-table__group td.data-table__money", text: "$10.00", minimum: 1
  end

  test "restoring All brings every row back and nothing was written" do
    assert_no_difference [ -> { Transaction.count }, -> { @budget.categories.count }, -> { MoneyMovement.count } ] do
      get users_budget_path(@budget.public_id, filter: "overspent")
    end
    get users_budget_path(@budget.public_id)
    assert_equal %w[Dining Groceries Loan], names.sort
  end

  test "an unknown filter means All and a filter with no matches says so" do
    get users_budget_path(@budget.public_id, filter: "bogus")
    assert_equal 3, names.size
    MonthAssignment.set!(budget: @budget, category: @dining, month: Date.current.beginning_of_month, amount: 0, user: @user)
    get users_budget_path(@budget.public_id, filter: "money_available")
    assert_empty names
    assert_select "p", text: "No categories match this filter."
  end

  test "another user's plan stays a 404 with a filter" do
    other = User.create!(email_address: "other-filters@example.com", password: "password123")
    plan = PlanLifecycle.create_plan(other, name: "Theirs")
    get users_budget_path(plan.public_id, filter: "overspent")
    assert_response :not_found
  end

  test "the filter chips and the hidden-categories link compose" do
    @groceries.update!(hidden: true)
    get users_budget_path(@budget.public_id, filter: "overspent")
    assert_select "a.budget-back-link[href=?]", users_budget_path(@budget.public_id, hidden: 1, filter: "overspent")
    get users_budget_path(@budget.public_id, filter: "overspent", hidden: 1)
    assert_select "a.shell-chip", text: "Money Available" do |links|
      assert_equal users_budget_path(@budget.public_id, filter: "money_available", hidden: 1), links.first["href"]
    end
    assert_select "a.shell-chip", text: "All" do |links|
      assert_equal users_budget_path(@budget.public_id, hidden: 1), links.first["href"]
    end
    assert_select "a.budget-back-link[href=?]", users_budget_path(@budget.public_id, filter: "overspent"), text: "Hide hidden categories"
    assert_select "p[role=status] a[href=?]", users_budget_path(@budget.public_id, hidden: 1), text: "View All"
  end

  test "a filter that hides nothing on an empty plan shows only the empty state" do
    @budget.categories.where(internal: false).update_all(deleted: true)
    get users_budget_path(@budget.public_id, filter: "overspent")
    assert_select "p", text: "No categories match this filter."
    assert_select "p[role=status]", text: /hidden by the/, count: 0
  end

  private
    def schedule_for(category, on:, account: @account, frequency: "never", transfer_account: nil)
      @budget.scheduled_transactions.create!(account: account, category: category, date_first: on, date_next: on,
        frequency: frequency, transfer_account: transfer_account, amount: -25_000)
    end
end
