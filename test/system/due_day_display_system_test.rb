require "application_system_test_case"

# #66 LOAN-08 due-day display slice: the target page and the loan account
# page carry the due day in a real browser (synthetic data only). The grid
# row waits on the funded-state capture and is out of scope.
class DueDayDisplaySystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = @user.budgets.create!(name: "Household")
    group = @plan.category_groups.create!(name: "Bills")
    @cat = group.categories.create!(budget: @plan, name: "Test Loan Payment")
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Test Loan", "type" => "autoLoan", "balance" => -9_750_000,
      "interest_rate" => 6, "minimum_payment" => 300_000 })
    @loan.update!(paired_category: @cat)
    MonthlyTarget.set_debt!(@cat, 400_000, month: Date.current.beginning_of_month)
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  test "Last Day shows End of the Month on both surfaces [reference]" do
    visit target_users_budget_category_path(@plan.public_id, @cat.public_id)
    assert_text "By the End of the Month."
    page.save_screenshot(ENV["DUE_SHOT"]) if ENV["DUE_SHOT"]
    visit edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    assert_text "Due: by the End of the Month."
    page.execute_script("document.getElementById('loan-payment-target').scrollIntoView({block: 'center'})")
    page.save_screenshot(ENV["DUE_SHOT_ACCT"]) if ENV["DUE_SHOT_ACCT"]
  end

  test "the 15th shows the ordinal on both surfaces [reference]" do
    @cat.update!(goal_day: 15)
    visit target_users_budget_category_path(@plan.public_id, @cat.public_id)
    assert_text "By the 15th of the Month."
    page.save_screenshot(ENV["DUE_SHOT2"]) if ENV["DUE_SHOT2"]
    visit edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    assert_text "Due: by the 15th."
    page.execute_script("document.getElementById('loan-payment-target').scrollIntoView({block: 'center'})")
    page.save_screenshot(ENV["DUE_SHOT2_ACCT"]) if ENV["DUE_SHOT2_ACCT"]
  end
end
