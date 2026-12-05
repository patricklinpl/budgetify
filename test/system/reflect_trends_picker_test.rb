require "application_system_test_case"

# Report filter picker (#312): search, group checkbox, Select All/None, Cancel
# restores what was ticked when the panel opened, Done applies.
class ReflectTrendsPickerTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Picker plan")
    group = @plan.category_groups.create!(name: "Test Needs")
    @pellets = group.categories.create!(budget: @plan, name: "Pellets")
    @petrol = group.categories.create!(budget: @plan, name: "Petrol")
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit users_budget_reflect_trends_path(@plan.public_id)
    find("#trends-categories summary").click
    assert_selector "#trends-categories[open][data-filter-picker-ready=true]"
  end

  test "search hides non-matching categories and a group checkbox ticks its visible children" do
    click_button "Select None"
    find("#trends-categories input[type=search]").set("pell")
    assert_selector "#trends-categories label[data-label=pellets]", visible: :visible
    assert_no_selector "#trends-categories label[data-label=petrol]", visible: :visible
    find("#trends-categories legend", text: "Test Needs").find("input[type=checkbox]").check
    assert find("#trends-categories input[value='#{@pellets.public_id}']").checked?
    assert_not find("#trends-categories input[value='#{@petrol.public_id}']", visible: :all).checked?
  end

  test "Select All and Select None, Cancel puts back the opening state, Done applies the filter" do
    assert find("#trends-categories input[value='#{@petrol.public_id}']").checked? # everything is selected by default
    click_button "Select None"
    assert_not find("#trends-categories input[value='#{@petrol.public_id}']").checked?
    click_button "Select All"
    assert find("#trends-categories input[value='#{@petrol.public_id}']").checked?
    click_button "Select None"
    find("#trends-categories input[value='#{@pellets.public_id}']").check
    click_button "Cancel"
    assert_no_selector "#trends-categories[open]"
    find("#trends-categories summary").click
    assert find("#trends-categories input[value='#{@petrol.public_id}']").checked?, "Cancel restores the opening state"
    click_button "Select None"
    find("#trends-categories input[value='#{@pellets.public_id}']").check
    within("#trends-categories") { click_button "Done" }
    assert_current_path(/filtered=1/)
    assert_selector "#trends-categories summary", text: "1 Selected Categories"
  end
end
