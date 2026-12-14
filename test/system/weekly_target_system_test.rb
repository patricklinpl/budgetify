require "application_system_test_case"

# Real browser run of the weekly target editor and Undo (#58 TARGET-03).
# Reference vector: weekly 200 on Saturday in December 2026 needs 800 (four
# Saturdays); Undo restores the previous configuration without funding
# changes. Synthetic data; date frozen.
class WeeklyTargetSystemTest < ApplicationSystemTestCase
  setup do
    travel_to Date.new(2026, 12, 13)
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Target plan")
    group = @plan.category_groups.create!(name: "Everyday")
    @category = group.categories.create!(budget: @plan, name: "Zebra fund")
    @month = Date.current.beginning_of_month
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  def open_editor
    visit target_users_budget_category_path(@plan.public_id, @category.public_id)
    assert_selector "[data-controller~=field][data-field-ready=true]"
  end

  test "Weekly shows a required day, saves 200 on Saturday as 800 for December, and Undo restores the monthly target" do
    MonthlyTarget.set!(@category, 150_000, month: @month)
    MonthAssignment.set!(budget: @plan, category: @category, month: @month, amount: 50_000, user: @user)
    open_editor
    assert_text "Target: $150.00 every month."
    assert_no_field "Every"

    choose "Weekly"
    assert_field "Every", visible: :visible
    assert_selector "label[for=target_amount]", text: "Set aside every week"
    find_field("Set aside every week").send_keys("200")
    assert_button "Save target", disabled: true # no day chosen yet

    select "Saturday", from: "Every" # leaving the amount does not save without a day
    assert_no_text "Choose a day of the week"
    assert_nil @category.reload.goal_day
    assert_button "Save target", disabled: false
    click_button "Save target"
    assert_text "Target saved."
    assert_text "Target: $200.00 every Saturday. December 2026 has 4 Saturdays (5, 12, 19, and 26): $800.00 needed this month, assigned $50.00."
    assert_equal [ 2, 6, 200_000 ], [ @category.reload.goal_cadence, @category.goal_day, @category.goal_target ]

    click_button "Undo"
    assert_text "Undid the target change."
    assert_text "Target: $150.00 every month."
    assert_equal [ 1, nil, 150_000 ], [ @category.reload.goal_cadence, @category.goal_day, @category.goal_target ]
    assert_equal 50_000, @category.month_category_for(@month).budgeted.to_i

    click_button "Redo"
    assert_text "Redid the target change."
    assert_text "$800.00 needed this month"
  end

  test "switching back to Monthly hides the day and relabels the amount" do
    open_editor
    choose "Weekly"
    assert_field "Every", visible: :visible
    choose "Monthly"
    assert_no_field "Every"
    field = find_field("Set aside every month")
    field.send_keys("75", :enter)
    assert_text "Target saved."
    assert_equal [ 1, nil, 75_000 ], [ @category.reload.goal_cadence, @category.goal_day, @category.goal_target ]
  end
end
