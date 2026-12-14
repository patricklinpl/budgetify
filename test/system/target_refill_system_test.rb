require "application_system_test_case"

# The amount label follows the editor's mode choice live (#58 TARGET-05 review):
# "Set aside every month" must not sit next to a selected Refill up to.
class TargetRefillSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Refill label proof")
    @cat = @plan.category_groups.create!(name: "Everyday").categories.create!(budget: @plan, name: "Dining")
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  test "the amount label tracks the mode and cadence choices" do
    visit target_users_budget_category_path(@plan.public_id, @cat.public_id)
    assert_selector "label[for=target_amount]", text: "Set aside every month"
    choose "Refill up to"
    assert_selector "label[for=target_amount]", text: "Refill up to each month"
    choose "Weekly"
    assert_selector "label[for=target_amount]", text: "Set aside every week"
    assert_no_selector "fieldset", text: "Next month I want to", visible: :visible
    choose "Monthly"
    assert_selector "label[for=target_amount]", text: "Refill up to each month"
    choose "Set aside another"
    assert_selector "label[for=target_amount]", text: "Set aside every month"
  end
end
