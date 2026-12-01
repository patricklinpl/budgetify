require "application_system_test_case"

# #66 LOAN-08 Slice F: a subtype (Student Loan) runs end to end in a real
# browser - creation wizard copy, pairing, the account page's loan sections,
# and the Edit Account subtype switch (synthetic data only).
class LoanSubtypesSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = @user.budgets.create!(name: "Household")
    group = @plan.category_groups.create!(name: "Bills")
    group.categories.create!(budget: @plan, name: "Education")
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  test "a Student Loan is set up from the wizard and its account page shows the loan sections" do
    visit new_users_budget_account_path(@plan.public_id)
    # [reference, captured 2026-12-01] the six subtypes sit in YNAB's order
    # and the payment help text is the same for each, verbatim.
    options = page.all("select#account_type option").map(&:text)
    assert_equal %w[Mortgage Auto\ Loan Student\ Loan Personal\ Loan Medical\ Debt Other\ Debt],
      options & %w[Mortgage Auto\ Loan Student\ Loan Personal\ Loan Medical\ Debt Other\ Debt]
    assert_text "Enter the total amount you are required to pay your lender each month, including principal, interest, escrow, fees, etc."
    fill_in "Account nickname", with: "Student Debt"
    select "Student Loan", from: "Account type"
    # [reference, captured 2026-12-01] escrow is a mortgage-only question.
    assert_no_field "Monthly escrow amount"
    fill_in "Current balance", with: "12000"
    fill_in "Interest rate (%)", with: "0"
    fill_in "Monthly payment required by your lender", with: "250"
    select "Use an existing category", from: "Pair a category (optional)"
    select "Education", from: "Existing category"
    page.save_screenshot(ENV["LOAN_SHOT"]) if ENV["LOAN_SHOT"]
    click_button "Add account"
    assert_text "Account added."
    loan = @plan.accounts.find_by!(name: "Student Debt")
    assert_equal [ "studentLoan", -12_000_000, 0, 250_000 ],
      [ loan.type, loan.balance, loan.interest_rate, loan.minimum_payment ]
    assert_equal "Education", loan.paired_category.name
    assert_not MonthlyTarget.debt?(loan.paired_category.reload), "no debt target is created"

    visit edit_users_budget_account_path(@plan.public_id, loan.public_id)
    assert_selector "#loan-simulator"
    assert_selector "#loan-payment"
    assert_selector "#loan-payment-target"
    page.save_screenshot(ENV["LOAN_SHOT2"]) if ENV["LOAN_SHOT2"]
  end

  test "switching the subtype from the Edit Account dialog is relabel-only [engineering]" do
    loan = Account.open!(budget: @plan, attributes: { "name" => "Student Debt", "type" => "studentLoan", "balance" => -12_000_000,
      "interest_rate" => 5, "minimum_payment" => 250_000 })
    visit edit_users_budget_account_path(@plan.public_id, loan.public_id)
    assert_equal "studentLoan", page.find("select#account_type").value
    select "Personal Loan", from: "Loan Type"
    click_button "Save account"
    assert_text "Account saved."
    loan.reload
    assert_equal "personalLoan", loan.type
    assert_equal [ 5, 250_000, -12_000_000 ], [ loan.interest_rate, loan.minimum_payment, loan.balance ]
  end
end
