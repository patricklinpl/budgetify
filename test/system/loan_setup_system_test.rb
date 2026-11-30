require "application_system_test_case"

# #66 LOAN-01: the add-account form sets up an Auto Loan end to end in a real
# browser (synthetic data only).
class LoanSetupSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = @user.budgets.create!(name: "Household")
    @plan.category_groups.create!(name: "Bills")
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  test "an Auto Loan is set up from the form with a new paired category" do
    visit new_users_budget_account_path(@plan.public_id)
    page.save_screenshot(ENV["LOAN_SHOT"]) if ENV["LOAN_SHOT"]
    fill_in "Account nickname", with: "Test Loan"
    select "Auto Loan", from: "Account type"
    fill_in "Current balance", with: "10000"
    fill_in "Interest rate (%)", with: "6"
    fill_in "Monthly payment required by your lender", with: "300"
    select "Create a new category", from: "Pair a category (optional)"
    fill_in "New category name", with: "Test Loan Category"
    select "Bills", from: "New category group"
    click_button "Add account"
    assert_text "Account added."
    loan = @plan.accounts.find_by!(name: "Test Loan")
    assert_equal [ -10_000_000, 6, 300_000 ], [ loan.balance, loan.interest_rate, loan.minimum_payment ]
    assert_equal "Test Loan Category", loan.paired_category.name
  end
end
