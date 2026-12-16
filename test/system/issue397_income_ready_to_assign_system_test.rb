require "application_system_test_case"

# #397 [reference: fixtures/undocumented/transactions/add/inflow_rta.json]
# Add income in the register categorized to Inflow: Ready to Assign and see
# Ready to Assign change on the plan page.
class Issue397IncomeReadyToAssignSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Income plan")
    @account = @plan.accounts.create!(name: "Checking", type: "checking")
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  test "add income categorized to Ready to Assign and see Ready to Assign change on plan page" do
    visit new_users_budget_account_transaction_path(@plan.public_id, @account.public_id)
    assert_selector "[data-controller~=field][data-field-ready=true]", minimum: 2

    fill_in "Payee", with: "Employer"
    select Budget::INFLOW_CATEGORY_NAME, from: "Category"
    fill_in "Inflow", with: "50.00"
    click_button "Save", exact: true

    assert_text "Transaction saved."
    assert_selector "td[data-label=Inflow]", text: "$50.00"

    # See Ready to Assign change on the plan page.
    visit users_budget_path(@plan.public_id)
    assert_text "Ready to Assign"
    assert_text "$50.00"
  end
end
