require "application_system_test_case"

class RecentMovesSystemTest < ApplicationSystemTestCase
  test "actor and type survive navigation and reload until reset" do
    user = users(:one)
    guest = users(:two)
    plan = PlanLifecycle.create_plan(user, name: "Recent moves")
    groceries = plan.categories.find_by!(name: "Groceries")
    dining = plan.categories.find_by!(name: "Dining out")
    month = Date.current.beginning_of_month
    MonthAssignment.set!(budget: plan, category: groceries, month: month, amount: 100_000, user: user)
    MonthAssignment.set!(budget: plan, category: dining, month: month, amount: 10_000, user: guest)
    MoneyMove.move!(budget: plan, source: groceries, destination: dining, month: month, amount: 30_000, user: user)

    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit users_budget_path(plan.public_id)
    click_link "Recent Moves"
    assert_selector "tbody tr", count: 3
    click_link "Assigned"
    assert_selector "tbody tr", count: 2
    select guest.email_address, from: "Actor"
    click_button "Apply"
    # Dining out already appears in the two-row list before Turbo applies the actor.
    assert_guest_assignment(guest)
    refresh
    assert_select "Actor", selected: guest.email_address
    assert_selector "a[aria-current=page]", text: "Assigned"
    assert_guest_assignment(guest)
    click_link "Moved"
    assert_text "No moves match these filters."
    assert_select "Actor", selected: guest.email_address
    click_link "Reset filters"
    assert_select "Actor", selected: "Everyone"
    assert_selector "a[aria-current=page]", text: "All"
    assert_selector "tbody tr", count: 3
  end

  private

  def assert_guest_assignment(guest)
    assert_selector "tbody tr", count: 1
    assert_selector "tbody tr", count: 1, text: "Assigned: Dining out"
    assert_selector "tbody tr td[data-label=By]", text: guest.email_address
  end
end
