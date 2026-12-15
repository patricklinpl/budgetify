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
# reachable. Underfunded uses supported plan needs; Overfunded stays disabled. Snoozed lists current-month snoozed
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

  test "All lists every category and the filter chips are links except the unbuilt ones" do
    get users_budget_path(@budget.public_id)
    assert_equal %w[Dining Groceries Loan], names.sort
    assert_select ".shell-chip--active", text: "All"
    assert_select "a.shell-chip", count: 5
    assert_select "button.shell-chip[disabled]", text: "Overfunded"
    assert_select "p[role=status]", text: /hidden by the/, count: 0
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
end
