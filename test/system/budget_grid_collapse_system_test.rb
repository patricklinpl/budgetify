require "application_system_test_case"

# #59 GRID-COLLAPSE-01 in a real browser, normal clicks only. Collapsing a group
# hides its category rows and keeps the group row and its totals; expanding
# restores the rows. Presentation only: no reorder, nothing is saved.
# [reference] Group totals of 43.21 assigned, -33.21 activity, 10 available come
# from the spec text of GRID-COLLAPSE-01. [engineering] The chevron button and its
# aria-expanded state are this app's own choice. Synthetic data.
class BudgetGridCollapseSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Collapse plan")
    @plan.categories.where(internal: false).update_all(deleted: true)
    @plan.category_groups.where(internal: false).update_all(deleted: true)
    account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    group = @plan.category_groups.create!(name: "Needs")
    groceries = group.categories.create!(budget: @plan, name: "Groceries")
    rent = group.categories.create!(budget: @plan, name: "Rent")
    month = Date.current.beginning_of_month
    MonthAssignment.set!(budget: @plan, category: groceries, month: month, amount: 30_000, user: @user)
    MonthAssignment.set!(budget: @plan, category: rent, month: month, amount: 13_210, user: @user)
    writer = TransactionWriter.new(@plan)
    writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601, "amount" => -33_210,
      "payee_name" => "Shop", "category_id" => groceries.public_id, "cleared" => "uncleared"))
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit users_budget_path(@plan.public_id)
  end

  def category_names = all("tr.data-table__row .budget-grid__label", visible: true).map(&:text)

  def group_row_text = find("tr.data-table__group", text: "Needs").text

  test "collapsing Needs hides the child rows, keeps the group totals and expanding restores them" do
    assert_selector "tr.data-table__group[data-group-id]", count: 1
    assert_selector "tr.data-table__row", count: 2
    before = group_row_text
    assert_match(/43\.21/, before)
    assert_match(/33\.21/, before)
    assert_match(/10\.00/, before)

    find("button[aria-label='Toggle group Needs'][aria-expanded='true']").click
    assert_selector "button[aria-label='Toggle group Needs'][aria-expanded='false']"
    assert_no_selector "tr.data-table__row", visible: true
    assert_equal before, group_row_text

    find("button[aria-label='Toggle group Needs'][aria-expanded='false']").click
    assert_selector "button[aria-label='Toggle group Needs'][aria-expanded='true']"
    assert_selector "tr.data-table__row", count: 2, visible: true
    assert_equal %w[Groceries Rent], category_names.sort
    assert_equal before, group_row_text
  end
end
