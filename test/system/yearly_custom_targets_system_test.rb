require "application_system_test_case"

# #412 in a real browser: Yearly, and Custom with the switch to Have a balance
# and back. Dates are set as Date values (written in ISO form), so they do not
# depend on the browser's date order.
class YearlyCustomTargetsSystemTest < ApplicationSystemTestCase
  setup do
    travel_to Date.new(2026, 12, 14)
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Yearly custom proof")
    @category = @plan.category_groups.create!(name: "Everyday").categories.create!(budget: @plan, name: "Vacation")
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    @page = target_users_budget_category_path(@plan.public_id, @category.public_id)
    visit @page
    assert_selector "[data-controller~=field][data-field-ready=true]"
  end

  test "Yearly: due date defaults to January 1 of next year, only its fields show, and it saves" do
    choose "Yearly"
    assert_equal "2027-01-01", find_field("Yearly: due date").value
    assert_no_field "Custom: due date"
    assert_no_field "Every", exact: true
    assert_selector "label", text: "Set aside every year"
    find_field("Yearly: due date").set(Date.new(2027, 2, 5))
    find("#target_amount").send_keys("200", :enter)
    assert_text "Target saved."
    assert_text "Set Aside Another $200.00 Each Year By Feb 5 2027"
    assert_text "Assign $66.67 this month to stay on track."
    assert_equal [ "NEED", 13, 1, true, Date.new(2027, 2, 5) ], @category.reload.values_at(*%w[goal_type goal_cadence goal_cadence_frequency goal_needs_whole_amount goal_target_date])
    visit @page
    assert_field "Yearly", checked: true
    assert_equal "2027-02-05", find_field("Yearly: due date").value
  end

  test "Custom: Fill up to every 2 months, switch to Have a balance clears it, switching back starts at January 1" do
    choose "Custom"
    choose "Fill up to"
    check "Custom: repeat"
    find_field("Custom: due date").set(Date.new(2026, 12, 31))
    find("#target_amount").send_keys("200", :enter)
    assert_text "Target saved."
    assert_text "Refill Up to $200.00 Every 2 Months By Dec 31 2026"

    choose "Have a balance of"
    assert_no_field "Custom: due date"
    assert_no_field "Custom: repeat"
    find("#target_amount").send_keys("200", :enter)
    assert_text "Have a Balance of $200.00 Eventually"
    assert_equal [ "TB", nil, nil, nil, nil ], @category.reload.values_at(*%w[goal_type goal_cadence goal_cadence_frequency goal_target_date goal_needs_whole_amount])

    choose "Fill up to"
    assert_equal "2027-01-01", find_field("Custom: due date").value
    assert_no_field "Repeat every (months)"
    assert_unchecked_field "Custom: repeat"
  end
end
