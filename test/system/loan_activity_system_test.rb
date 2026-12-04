require "application_system_test_case"

# #66 LOAN-03: record a loan fee and credit in a real browser (synthetic data).
class LoanActivitySystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = @user.budgets.create!(name: "Household")
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Test Loan", "type" => "autoLoan", "balance" => -10_000_000,
      "interest_rate" => 6, "minimum_payment" => 300_000 })
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  test "a fee and a credit change the loan balance from the edit page" do
    visit edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    # Scoped: the edit page also carries the LOAN-04 payment form, whose
    # Amount and Memo labels match this form's.
    within("#loan-activity") do
      select "Fee or charge", from: "Type"
      fill_in "Amount", with: "20"
      fill_in "Memo", with: "late fee"
      page.save_screenshot(ENV["LOAN_SHOT"]) if ENV["LOAN_SHOT"]
      click_button "Record"
    end
    assert_text "Loan fee recorded."
    assert_equal(-10_020_000, @loan.reload.balance)
    visit edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    within("#loan-activity") do
      select "Credit or refund", from: "Type"
      fill_in "Amount", with: "10"
      click_button "Record"
    end
    assert_text "Loan credit recorded."
    assert_equal(-10_010_000, @loan.reload.balance)
  end
end
