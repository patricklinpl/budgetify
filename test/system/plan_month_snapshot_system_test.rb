require "application_system_test_case"

class PlanMonthSnapshotSystemTest < ApplicationSystemTestCase
  test "a real past-month visit has no Undo shortcut and Today restores assignment editing" do
    travel_to Date.new(2026, 12, 14) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Month navigation")
      group = plan.category_groups.create!(name: "Everyday")
      dining = group.categories.create!(budget: plan, name: "Sample dining")
      dining.month_categories.create!(month: Date.new(2026, 10, 1), budgeted: 15_000)
      dining.month_categories.create!(month: Date.new(2026, 11, 1), budgeted: 45_000)
      MonthlyTarget.set!(dining, 50_000, month: Date.current.beginning_of_month)
      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit users_budget_path(plan.public_id)
      assert_selector "section[aria-label='Budget for December 2026']"
      find("a[aria-label='Target for Sample dining']").click
      assert_selector ".target-page"
      click_button "Snooze target for this month"
      assert_button "Snooze target for this month (on)"
      assert_button "Undo", disabled: false
      click_link "Back to the plan"
      assert_button "Undo", disabled: false
      find("a[aria-label='Previous month']").click
      assert_selector "h2", text: "November 2026 snapshot"
      find("a[aria-label='Previous month']").click
      assert_selector "h2", text: "October 2026 snapshot"
      assert_selector "button[aria-label='Previous month'][disabled]"
      find("a[aria-label='Next month']").click
      assert_selector "h2", text: "November 2026 snapshot"
      assert_no_selector "main form:not([data-month-note-form]), [data-controller~='undo-shortcuts']", visible: :all
      before = [ MonthCategory.count, UndoStep.count, plan.reload.knowledge ]
      assert_operator UndoStep.count, :>, 0
      visit users_budget_path(plan.public_id, month: "2026-11")
      assert_equal before, [ MonthCategory.count, UndoStep.count, plan.reload.knowledge ]
      find("body").send_keys([ :control, "z" ], [ :control, :shift, "z" ], :enter)
      assert_selector "h2", text: "November 2026 snapshot"
      assert_equal before, [ MonthCategory.count, UndoStep.count, plan.reload.knowledge ]
      click_link "Today"
      assert_selector "section[aria-label='Budget for December 2026']"
      assert_selector "form.budget-grid__assigned", minimum: 1, visible: :all
      assert_selector "a[aria-label='Next month'][href='#{users_budget_path(plan.public_id, month: "2027-01")}']"
    end
  end
end
