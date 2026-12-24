require "application_system_test_case"

# #59 GRID-COLLAPSE-01 bulk controls (fixtures/undocumented/views/collapse/collapse_all.json):
# Collapse all / Expand all use the per-group state, survive reload, are isolated per
# plan, and leave totals, money and order alone. Synthetic data, real Chrome.
class BudgetGridCollapseAllSystemTest < ApplicationSystemTestCase
  def build_plan(name)
    plan = PlanLifecycle.create_plan(@user, name: name)
    plan.categories.where(internal: false).update_all(deleted: true)
    plan.category_groups.where(internal: false).update_all(deleted: true)
    needs = plan.category_groups.create!(name: "Needs")
    fun = plan.category_groups.create!(name: "Fun")
    g = needs.categories.create!(budget: plan, name: "Groceries")
    r = needs.categories.create!(budget: plan, name: "Rent")
    f = fun.categories.create!(budget: plan, name: "Games")
    month = Date.current.beginning_of_month
    MonthAssignment.set!(budget: plan, category: g, month: month, amount: 30_000, user: @user)
    MonthAssignment.set!(budget: plan, category: r, month: month, amount: 13_210, user: @user)
    MonthAssignment.set!(budget: plan, category: f, month: month, amount: 5_000, user: @user)
    plan
  end

  setup do
    @user = users(:one)
    @plan = build_plan("Collapse all plan")
    @other = build_plan("Other plan")
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit users_budget_path(@plan.public_id)
  end

  def group_rows = all("tr.data-table__group", visible: true).map(&:text)
  def category_names = all("tr.data-table__row .budget-grid__label", visible: true).map(&:text)
  def toggle(name, expanded) = "button[aria-label='Toggle group #{name}'][aria-expanded='#{expanded}']"

  test "Collapse all and Expand all cover mixed state, two groups, totals, order and reload" do
    assert_selector "tr.data-table__group", count: 2
    assert_button "Collapse all", exact: true
    assert_no_button "Expand all", exact: true
    groups_before = group_rows
    names_before = category_names
    assert_equal 3, names_before.size

    # Mixed state: one group collapsed individually, both bulk controls offered.
    find(toggle("Fun", "true")).click
    assert_selector "tr.data-table__row", count: 2, visible: true
    assert_button "Collapse all", exact: true
    assert_button "Expand all", exact: true

    click_button "Collapse all", exact: true
    assert_selector "tr.data-table__row", visible: true, count: 0
    assert_selector toggle("Needs", "false")
    assert_selector toggle("Fun", "false")
    assert_equal groups_before, group_rows
    assert_button "Expand all", exact: true
    assert_no_button "Collapse all", exact: true
    assert_equal "Expand all", page.evaluate_script("document.activeElement.textContent.trim()")

    page.refresh
    assert_selector toggle("Needs", "false")
    assert_selector toggle("Fun", "false")
    assert_selector "tr.data-table__row", visible: true, count: 0

    # Other plan is isolated.
    visit users_budget_path(@other.public_id)
    assert_selector "tr.data-table__row", count: 3, visible: true
    assert_button "Collapse all", exact: true

    visit users_budget_path(@plan.public_id)
    # Individual toggle still works, then Expand all restores everything in order.
    find(toggle("Needs", "false")).click
    assert_selector "tr.data-table__row", count: 2, visible: true
    click_button "Expand all", exact: true
    assert_equal names_before, category_names
    assert_equal groups_before, group_rows
    assert_no_button "Expand all", exact: true

    page.refresh
    assert_selector "tr.data-table__row", count: 3, visible: true
    assert_equal names_before, category_names
  end

  test "bulk controls are keyboard operable" do
    find("button", exact_text: "Collapse all").send_keys(:enter)
    assert_selector "tr.data-table__row", visible: true, count: 0
    find("button", exact_text: "Expand all").send_keys(:space)
    assert_selector "tr.data-table__row", visible: true, count: 3
  end
end
