require "test_helper"
require "application_system_test_case"

# #66 LOAN-08 (#302) [reference, captured 2026-12-02]: paying a loan off to
# $0.00 through the Update Balance wizard (No -> $0 -> Difference review ->
# Changes review -> success -> Done) lands on the register with the payoff
# celebration banner; Let's Celebrate opens the modal with confetti; Not Now
# closes it and the banner stays gone. End-to-end only; the banner content
# assertions live in test/integration/loan_payoff_celebration_test.rb.
class LoanPayoffCelebrationSystemTest < ApplicationSystemTestCase
  setup do
    travel_to Date.new(2026, 12, 2)
    @user = users(:one)
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    @plan = @user.budgets.create!(name: "Household")
    group = @plan.category_groups.create!(name: "Wants")
    @cat = group.categories.create!(budget: @plan, name: "Car Cat")
    @loan = Account.open!(budget: @plan, attributes: { "name" => "TEST Auto Loan", "type" => "autoLoan", "balance" => -9_750_000 })
    @loan.update!(interest_rate: 6, minimum_payment: 300_000, paired_category: @cat)
    cash = Account.open!(budget: @plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 0 })
    payee = @plan.payees.create!(name: "Transfer")
    @plan.transactions.create!(account: @loan, payee: payee, transfer_account: cash, date: Date.new(2026, 11, 15),
      amount: 250_000, cleared: "cleared", approved: true).apply_amounts!(+1)
    @base = "/users/budgets/#{@plan.public_id}"
  end

  teardown { travel_back }

  test "the wizard paying a loan to $0 lands on the celebration; the modal opens and Not Now ends it [reference]" do
    visit users_budget_account_balance_update_path(@plan.public_id, @loan.public_id)
    click_button "No"
    fill_in "Current balance at your financial institution", with: "0"
    click_button "Next"
    assert_text "Difference"
    click_button "Next" # Difference review
    assert_text "Balance Adjustment"
    click_button "Next" # Changes review
    click_link "Done"

    assert_selector "h1", text: "TEST Auto Loan"
    assert_selector "[aria-label='Loan paid off']", text: "Another debt bites the dust."
    assert_text "This calls for confetti. We're loading the cannon."

    click_on "Let's Celebrate"
    assert_selector "#dlg-celebrate[open]"
    within "#dlg-celebrate" do
      assert_text "Celebrate your Budgetify win!"
      assert_text "You paid off $250."
      assert_text "Make this moment a memory by sharing it."
      assert_no_text "Share Your Win"
      click_on "Not Now"
    end

    assert_selector "h1", text: "TEST Auto Loan"
    assert_no_selector "[aria-label='Loan paid off']"
    assert @loan.reload.celebration_dismissed_at.present?
  end
end
