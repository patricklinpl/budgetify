require "application_system_test_case"

# #58 TARGET-02 and TARGET-05, fixtures/undocumented/targets/{snooze_target,view_target}.
class RecurringTargetPreviewSystemTest < ApplicationSystemTestCase
  setup do
    travel_to Date.new(2026, 12, 14)
    @month = Date.current.beginning_of_month
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Target previews")
    Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 1_000_000 })
    @group = @plan.category_groups.create!(name: "Everyday")
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  test "weekly snooze suppresses December only and survives navigation" do
    weekly = category("Saturday trip")
    MonthlyTarget.set_weekly!(weekly, 200_000, weekday: 6, month: @month)
    visit users_budget_path(@plan.public_id)
    assert_selector "tr", text: /Saturday trip.*\$400.00 more needed/m
    check_preview(weekly, "$1,000.00 more needed this month")
    find("a[aria-label='Target for Saturday trip']").click
    assert_no_button "Assign remaining"
    click_button "Snooze target for this month"
    assert_button "Snooze target for this month (on)"
    click_button "Undo", exact: true
    assert_button "Snooze target for this month", exact: true
    click_button "Redo", exact: true
    assert_button "Snooze target for this month (on)"
    refresh
    assert_text "Snoozed this month"
    click_link "Back to the plan"
    assert_selector "tr", text: "Saturday trip"
    assert_no_text "$400.00 more needed"
    assert_equal 0, MonthlyTarget.auto_need(weekly.reload, @month)
    within(".shell-chips") { click_link "Snoozed" }
    assert_current_path(/filter=snoozed/)
    assert_selector "tr", text: "Saturday trip"
    within(".shell-chips") { click_link "Underfunded" }
    assert_current_path(/filter=underfunded/)
    assert_no_selector "tr", text: "Saturday trip"
    visit users_budget_path(@plan.public_id)
    check_preview(weekly, "$1,000.00 more needed this month")
    find("a[aria-label='Target for Saturday trip']").click
    click_button "Snooze target for this month (on)"
    assert_text "Target reactivated"
    click_link "Back to the plan"
    assert_selector "tr", text: /Saturday trip.*\$400.00 more needed/m
    assert_equal 400_000, MonthlyTarget.auto_need(weekly.reload, @month)
    assert_equal [ 200_000, 6, 2 ], weekly.values_at(:goal_target, :goal_day, :goal_cadence)
    assert_equal [ [ @month, 0, 0, false ] ], weekly.month_categories.pluck(:month, :budgeted, :activity, :snoozed)
  end

  test "monthly preview separates refill progress from carryover and masks all target amounts" do
    monthly = category("Set aside")
    refill = category("Refill")
    MonthlyTarget.set!(monthly, 200_000, month: @month)
    MonthlyTarget.snooze!(monthly, month: @month, snoozed: true)
    MonthlyTarget.set!(refill, 200_000, month: @month, refill: true)
    MonthAssignment.set!(budget: @plan, category: refill, month: @month, amount: 100_000, user: @user)
    visit users_budget_path(@plan.public_id)
    check_preview(monthly, "$200.00 more needed this month") do
      within(row(refill)) do
        assert_text "Refill up to $200.00. 0% funded ($0.00). $200.00 to go."
        assert_selector "[data-label=Available]", text: "$100.00"
        assert_selector "button[disabled]", text: "Snooze target for this month"
      end
      click_button id: "plan-menu-trigger"
      within("#plan-menu") { click_button "Hide Amounts" }
      within("#hide-amounts-dialog") { click_button "Continue" }
      assert_selector ".budget-grid__need-text .money", text: "•••••", count: 4
      assert_no_selector ".budget-grid__need-text", text: /\$/
      click_button id: "plan-menu-trigger"
      within("#plan-menu") { click_button "Unhide Amounts" }
      assert_selector row(refill), text: "$200.00 to go"
    end
  ensure
    page.execute_script('window.localStorage.removeItem("budgetify.hideAmounts")')
  end

  test "next month counts its own assignments and historical snapshots stay read-only" do
    weekly = category("Saturday fund")
    monthly = category("Monthly fund")
    monthly.month_categories.create!(month: @month.prev_month, budgeted: 15_000)
    MonthlyTarget.set_weekly!(weekly, 200_000, weekday: 6, month: @month)
    MonthlyTarget.set!(monthly, 200_000, month: @month)
    [ weekly, monthly ].each do |item|
      MonthAssignment.set!(budget: @plan, category: item, month: @month.next_month, amount: 200_000, user: @user)
    end
    visit users_budget_path(@plan.public_id)
    check_preview(weekly, "$800.00 more needed this month") do
      assert_selector row(monthly), text: "Target met"
      assert_selector "button[disabled]", text: "Snooze target for this month", count: 2
    end
    find("a[aria-label='Previous month']").click
    assert_selector "#snapshot-title", text: "November 2026"
    assert_no_selector "button", text: "Snooze target for this month", visible: :all
    assert_no_selector ".budget-grid__need-text"
  end

  private
    def category(name)
      @group.categories.create!(budget: @plan, name: name)
    end

    def row(category)
      "[data-snapshot-category='#{category.public_id}']"
    end

    def check_preview(category, need)
      before = [ @plan.reload.knowledge, MonthCategory.order(:id).map(&:attributes) ]
      find("a[aria-label='Next month']").click
      assert_selector "#snapshot-title", text: "January 2027"
      refresh
      within(row(category)) do
        assert_text need
        assert_selector "button[disabled][aria-pressed=false]", text: "Snooze target for this month"
        assert_no_selector "form button[aria-pressed]", visible: :all
      end
      yield if block_given?
      click_link "Today"
      assert_current_path users_budget_path(@plan.public_id)
      assert_equal before, [ @plan.reload.knowledge, MonthCategory.order(:id).map(&:attributes) ]
    end
end
