require "application_system_test_case"

class PlanMonthNotesSystemTest < ApplicationSystemTestCase
  test "save, navigate, reload and Escape keep only the saved note in its month" do
    travel_to Date.new(2026, 12, 14) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Month notes")
      group = plan.category_groups.create!(name: "Everyday")
      dining = group.categories.create!(budget: plan, name: "Sample dining")
      dining.month_categories.create!(month: Date.new(2026, 11, 1), budgeted: 40_000)
      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit users_budget_path(plan.public_id)
      find("a[aria-label='Previous month']").click
      assert_selector "h2", text: "November 2026 snapshot"
      assert_text "Only this month’s note can be edited."
      assert_no_selector "main form:not([data-month-note-form]), [data-controller~='undo-shortcuts']", visible: :all
      knowledge = plan.reload.server_knowledge
      before = [ MonthCategory.order(:id).pluck(:id, :budgeted, :activity), UndoStep.count ]
      click_button "Add month note"
      fill_in "Note", with: "November first line\nNovember second line"
      click_button "Save note"
      assert_selector "[data-month-note-text]", text: "November second line"
      click_link "Today"
      assert_text "No note for this month."
      assert_no_text "November second line"
      find("a[aria-label='Previous month']").click
      assert_selector "[data-month-note-text]", text: "November second line"
      refresh
      assert_selector "[data-month-note-text]", text: "November second line"
      saved = plan.plan_month_notes.sole.attributes

      click_button "Edit month note"
      fill_in "Note", with: "Unsaved replacement"
      find("textarea").send_keys(:escape)
      assert_no_selector "dialog[open]"
      assert_equal saved, plan.plan_month_notes.sole.reload.attributes
      click_button "Edit month note"
      assert_field "Note", with: "November first line\nNovember second line"
      click_button "Cancel"
      assert_equal before, [ MonthCategory.order(:id).pluck(:id, :budgeted, :activity), UndoStep.count ]
      # One saved note moves the plan's knowledge once, for the months delta (#426); Escape and Cancel do not.
      assert_equal knowledge + 1, plan.reload.server_knowledge
    end
  end
end
