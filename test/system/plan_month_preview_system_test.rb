require "application_system_test_case"

class PlanMonthPreviewSystemTest < ApplicationSystemTestCase
  test "the arrow and picker open next month's preview, with Today restoring edits" do
    travel_to Date.new(2026, 12, 14) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Next month preview")
      Account.open!(budget: plan, attributes: { "name" => "Sample checking", "type" => "checking", "balance" => 1_000_000 })
      group = plan.category_groups.create!(name: "Everyday")
      vacation = group.categories.create!(budget: plan, name: "Sample vacation")
      dining = group.categories.create!(budget: plan, name: "Sample dining")
      vacation.month_categories.create!(month: Date.new(2026, 12, 1), budgeted: 100_000)
      dining.month_categories.create!(month: Date.new(2027, 1, 1), budgeted: 40_000)
      MonthlyTarget.set!(dining, 50_000, month: Date.current.beginning_of_month)
      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit users_budget_path(plan.public_id)
      find("a[aria-label='Target for Sample dining']").click
      click_button "Snooze target for this month"
      assert_button "Snooze target for this month (on)"
      click_link "Back to the plan"
      assert_button "Undo", disabled: false
      before = [ plan.reload.knowledge, MonthCategory.order(:id).map(&:attributes), PlanMonthNote.count ]

      find("a[aria-label='Next month']").click
      assert_current_path users_budget_path(plan.public_id, month: "2027-01")
      assert_preview(dining, vacation)
      refresh
      assert_preview(dining, vacation)
      # #409: next month has an editor now, so a reload of it clears Undo as on the plan page.
      assert_button "Undo", disabled: true
      # #409: next month has Undo and Redo (and their keys) like the plan, so Ctrl+Z is not inert
      # here; the key press is covered in next_month_assign_system_test.rb.
      find("a[aria-label='Previous month']").click
      assert_selector "section[aria-label='Budget for December 2026']"
      assert_no_selector "html[data-turbo-preview]", visible: :all

      click_button "December 2026"
      within "#month-picker-panel" do
        click_button "Next Year"
        assert_selector "button[disabled][aria-label='February 2027']"
        find("a[aria-label='January 2027']").click
      end
      assert_preview(dining, vacation)
      click_button "January 2027"
      assert_selector "#month-picker-panel a[aria-current='true'][aria-label='January 2027']"
      find("#month-picker-panel :focus").send_keys(:escape)
      assert_no_selector "#month-picker-panel"

      click_button id: "plan-menu-trigger"
      within("#plan-menu") { click_button "Hide Amounts" }
      within("#hide-amounts-dialog") { click_button "Continue" }
      assert_selector "[data-snapshot-category='#{dining.public_id}'] [data-label=Assigned]", text: "•••••"
      assert_no_text "$860.00"
      click_button id: "plan-menu-trigger"
      within("#plan-menu") { click_button "Unhide Amounts" }
      assert_preview(dining, vacation)

      click_link "Today"
      assert_current_path users_budget_path(plan.public_id)
      assert_selector "section[aria-label='Budget for December 2026']"
      assert_selector "form.budget-grid__assigned", minimum: 1
      assert_button "Undo", disabled: true
      assert_equal before, [ plan.reload.knowledge, MonthCategory.order(:id).map(&:attributes), PlanMonthNote.count ]
    end
  ensure
    page.execute_script('window.localStorage.removeItem("budgetify.hideAmounts")')
  end

  private
    def assert_preview(dining, vacation)
      assert_selector "h2", text: "January 2027 preview"
      assert_text "This preview shows next month’s recorded amounts"
      assert_text "no rollover happens"
      assert_selector "button[aria-label='Next month'][disabled]"
      assert_selector "[data-snapshot-category='#{dining.public_id}'] [data-label=Assigned]", text: "$40.00"
      assert_selector "[data-snapshot-category='#{vacation.public_id}'] [data-label=Available]", text: "$100.00"
      assert_selector ".shell-panel-row", text: /Ready to Assign\s*\$860\.00/
      # #409: next month has Assigned editors and Undo and Redo, but no note form.
      assert_no_selector "main form:not(.budget-grid__assigned), [data-month-note-form]", visible: :all
      assert_selector "[data-controller~='undo-shortcuts']", count: 1, visible: :all
    end
end
