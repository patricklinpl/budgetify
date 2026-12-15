require "test_helper"

class PlanMonthSnapshotTest < ActionDispatch::IntegrationTest
  TURBO = { "X-Turbo-Request-Id" => "t1" }.freeze

  setup do
    travel_to Date.new(2026, 12, 14)
    @user = User.create!(email_address: "snapshot@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Snapshots")
    group = @budget.category_groups.create!(name: "Everyday")
    @dining = group.categories.create!(budget: @budget, name: "Sample dining")
    @empty = group.categories.create!(budget: @budget, name: "No activity in November")
    @dining.month_categories.create!(month: Date.new(2026, 11, 1), budgeted: 40_000, activity: -10_000)
    @dining.month_categories.create!(month: Date.new(2026, 12, 1), budgeted: 12_000, activity: -2_000)
  end

  test "previous month shows its own figures and no financial actions, next and Today restore editing" do
    path = users_budget_path(@budget.public_id)
    snapshot = users_budget_path(@budget.public_id, month: "2026-11")
    get path
    assert_select "a[aria-label='Previous month'][href=?]", snapshot
    assert_select "a[aria-label='Next month'][href=?]", users_budget_path(@budget.public_id, month: "2027-01")
    assert_select "form.budget-grid__assigned", minimum: 1

    assert_no_changes -> { [ MonthCategory.count, UndoStep.count, @budget.reload.knowledge ] } do
      get snapshot, headers: TURBO
    end
    assert_response :success
    assert_select "h2", text: "November 2026 snapshot"
    assert_select "tr[data-snapshot-category=?]", @dining.public_id do
      assert_select "td[data-label=Assigned]", text: "$40.00"
      assert_select "td[data-label=Activity]", text: "-$10.00"
      assert_select "td[data-label=Available]", text: "$30.00"
    end
    assert_select "tr[data-snapshot-category=?]", @empty.public_id do
      assert_select "td[data-label=Assigned]", text: "—"
      assert_select "td[data-label=Activity]", text: "—"
    end
    assert_select "dl div", text: /Assigned\s*\$40\.00/
    assert_select "dl div", text: /Activity\s*-\$10\.00/
    assert_select "dl div", text: /Available\s*\$30\.00/
    assert_select "main form:not([data-month-note-form]), [data-controller~='undo-shortcuts']", count: 0
    assert_select "a[href*='/auto_assign'], a[href*='/target'], a[href*='/cover']", count: 0
    assert_select "button[aria-label='Previous month'][disabled]"
    assert_select "a[aria-label='Next month'][href=?]", path
    assert_select "a[href=?]", path, text: "Today"

    get path, headers: TURBO
    assert_select "input[name='assigned[amount]'][value='12.00']"
    assert_select "[data-controller~='undo-shortcuts']"
  end

  test "unsupported future, malformed and pre-plan months do not open an editable plan under that month" do
    %w[2027-02 2026-12 2026-99 nonsense 2026-10].each do |month|
      get users_budget_path(@budget.public_id, month: month), headers: TURBO
      assert_response :not_found
    end
  end
end
