require "application_system_test_case"

class PlanMonthPickerSystemTest < ApplicationSystemTestCase
  # #59 VIEW-06 picker [reference: fixtures/undocumented/views/month_navigation]:
  # the month title opens a year panel with Previous Year / Next Year steppers;
  # disabled months are a no-op; choosing an enabled month navigates there.
  test "picker jumps across the year boundary and writes nothing" do
    travel_to Date.new(2027, 1, 14) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Month picker")
      group = plan.category_groups.create!(name: "Everyday")
      dining = group.categories.create!(budget: plan, name: "Sample dining")
      dining.month_categories.create!(month: Date.new(2026, 11, 1), budgeted: 20_000)
      dining.month_categories.create!(month: Date.new(2026, 12, 1), budgeted: 40_000)
      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit users_budget_path(plan.public_id)
      assert_selector "section[aria-label='Budget for January 2027']"
      before = [ MonthCategory.order(:id).pluck(:id, :budgeted, :activity), PlanMonthNote.count, UndoStep.count, plan.reload.knowledge ]

      # Opens from the month title on the displayed year [reference: click the title].
      click_button "January 2027"
      assert_selector "#month-picker-panel:not([hidden])"
      within "#month-picker-panel" do
        assert_text "2027"
        assert_button "Previous Year"
        assert_button "Next Year", disabled: true
        assert_selector "a[aria-current='true'][aria-label='January 2027']"
        assert_selector "button[disabled][aria-label='March 2027']"
        assert_no_selector "a[aria-label='March 2027']"
      end

      # Year boundary backwards: 2026 shows only November on, everything
      # earlier disabled [reference: disabled months do nothing when clicked].
      click_button "Previous Year"
      within "#month-picker-panel" do
        assert_text "2026"
        assert_button "Previous Year", disabled: true
        assert_button "Next Year"
        assert_selector "a[aria-label='November 2026']"
        assert_selector "a[aria-label='December 2026']"
        assert_selector "button[disabled][aria-label='October 2026']"
        assert_selector "button[disabled][aria-label='January 2026']"
      end
      assert_selector "#month-picker-panel button:focus", text: "Next Year"
      find("#month-picker-panel a[aria-label='November 2026']").click
      assert_selector "h2", text: "November 2026 snapshot"
      assert_current_path users_budget_path(plan.public_id, month: "2026-11")
      assert_selector "button[aria-label='Previous month'][disabled]"

      # From the snapshot, step forward and pick the current month: lands on
      # the regular editing page, not a snapshot [reference: select a month by name].
      click_button "November 2026"
      within "#month-picker-panel" do
        click_button "Next Year"
        assert_text "2027"
        assert_selector "a[aria-label='January 2027']"
      end
      assert_selector "#month-picker-panel button:focus", text: "Previous Year"
      find("#month-picker-panel a[aria-label='January 2027']").click
      assert_selector "section[aria-label='Budget for January 2027']"
      assert_no_selector "h2", text: "snapshot"

      # Escape closes without navigating; outside click closes too.
      assert_no_selector "html[data-turbo-preview]", visible: :all
      find("#month-picker-trigger").send_keys(:arrow_down)
      assert_selector "#month-picker-panel:not([hidden])"
      assert_selector "#month-picker-panel button:focus", text: "Previous Year"
      find("#month-picker-panel :focus").send_keys(:arrow_down)
      assert_selector "#month-picker-panel a:focus[aria-label='January 2027']"
      find("#month-picker-panel :focus").send_keys(:escape)
      assert_no_selector "#month-picker-panel"
      assert_selector "#month-picker-trigger:focus"
      assert_selector "section[aria-label='Budget for January 2027']"
      click_button "January 2027"
      assert_selector "#month-picker-panel:not([hidden])"
      find(".shell-pill-label", text: /Money Assigned|Ready to Assign/).click
      assert_no_selector "#month-picker-panel"

      assert_equal before, [ MonthCategory.order(:id).pluck(:id, :budgeted, :activity), PlanMonthNote.count, UndoStep.count, plan.reload.knowledge ]
    end
  end

  test "reopening the picker starts on the displayed plan year after dismissal" do
    travel_to Date.new(2027, 1, 14) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Month picker")
      group = plan.category_groups.create!(name: "Everyday")
      dining = group.categories.create!(budget: plan, name: "Sample dining")
      dining.month_categories.create!(month: Date.new(2026, 11, 1), budgeted: 20_000)
      dining.month_categories.create!(month: Date.new(2027, 1, 1), budgeted: 40_000)
      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit users_budget_path(plan.public_id)
      assert_selector "section[aria-label='Budget for January 2027']"
      original = [ dining.month_categories.order(:id).pluck(:id, :budgeted, :activity), plan.plan_month_notes.count, UndoStep.count, plan.reload.knowledge ]

      click_button "January 2027"
      click_button "Previous Year"
      assert_selector "#month-picker-panel .shell-month-picker__year", exact_text: "2026"
      save_screenshot("month-picker-browsed.png")
      find("#month-picker-panel :focus").send_keys(:escape)
      assert_selector "#month-picker-trigger:focus[aria-expanded=false]"
      assert_current_path users_budget_path(plan.public_id)

      find("#month-picker-trigger").send_keys(:arrow_down)
      assert_selector "#month-picker-panel:not([hidden])"
      save_screenshot("month-picker-reopened.png")
      assert_selector "#month-picker-panel .shell-month-picker__year", exact_text: "2027"
      assert_selector "#month-picker-panel a[aria-current='true'][aria-label='January 2027']"
      assert_selector "#month-picker-panel button:focus", text: "Previous Year"
      click_button "Previous Year"
      find(".shell-pill-label", text: /Money Assigned|Ready to Assign/).click
      assert_no_selector "#month-picker-panel"
      click_button "January 2027"
      assert_selector "#month-picker-panel .shell-month-picker__year", exact_text: "2027"
      assert_selector "#month-picker-panel a[aria-current='true'][aria-label='January 2027']"

      click_button "Previous Year"
      find("#month-picker-panel a[aria-label='November 2026']").click
      assert_selector "h2", text: "November 2026 snapshot"
      assert_current_path users_budget_path(plan.public_id, month: "2026-11")
      save_screenshot("month-picker-selected.png")
      assert_equal original, [ dining.month_categories.order(:id).pluck(:id, :budgeted, :activity), plan.plan_month_notes.count, UndoStep.count, plan.reload.knowledge ]
    end
  end

  test "Tab and Shift+Tab close the picker and continue from its trigger [engineering]" do
    travel_to Date.new(2027, 1, 14) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Picker keyboard path")
      dining = plan.category_groups.create!(name: "Everyday").categories.create!(budget: plan, name: "Sample dining")
      dining.month_categories.create!(month: Date.new(2026, 12, 1), budgeted: 20_000)
      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit users_budget_path(plan.public_id)
      assert_selector "section[aria-label='Budget for January 2027']"
      before = [ dining.month_categories.order(:id).pluck(:id, :budgeted, :activity), plan.reload.knowledge ]
      assert_selector 'a[aria-label="Previous month"]'
      assert_selector 'a[aria-label="Next month"]'

      find("#month-picker-trigger").send_keys(:arrow_down)
      assert_selector "#month-picker-panel :focus"
      find("#month-picker-panel :focus").send_keys(:tab)
      assert_no_selector "#month-picker-panel"
      save_screenshot("menu-tab-forward.png")
      assert_selector 'a[aria-label="Next month"]:focus'

      find("#month-picker-trigger").send_keys(:arrow_down)
      find("#month-picker-panel :focus").send_keys([ :shift, :tab ])
      assert_no_selector "#month-picker-panel"
      save_screenshot("menu-tab-backward.png")
      assert_selector 'a[aria-label="Previous month"]:focus'
      assert_current_path users_budget_path(plan.public_id)
      assert_equal before, [ dining.month_categories.order(:id).pluck(:id, :budgeted, :activity), plan.reload.knowledge ]
    end
  end
end
