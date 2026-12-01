require "application_system_test_case"

# #66 LOAN-MORTGAGE-01: add an unlinked Mortgage with escrow in a real
# browser, normal user interaction only. [reference] audit 2026-11-23: a
# mortgage setup asks the escrow/impound question; payment minus escrow
# amortizes (1000 @ 5%, 100 - 20 = 80 -> 13 payments -> Dec 2027). Synthetic
# data; date frozen for determinism.
class LoanMortgageSystemTest < ApplicationSystemTestCase
  setup do
    travel_to Date.new(2026, 11, 30)
    @user = users(:one)
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    @plan = @user.budgets.create!(name: "Pay plan")
    @car = Account.open!(budget: @plan, attributes: { "name" => "Car", "type" => "autoLoan", "balance" => -9_750_000 })
    @car.update!(interest_rate: 6, minimum_payment: 300_000)
  end

  teardown { travel_back }

  test "adding a mortgage with escrow saves it and the edit page shows the escrow-aware payoff" do
    visit new_users_budget_account_path(@plan.public_id)
    fill_in "Account nickname", with: "Home"
    select "Mortgage", from: "Account type"
    fill_in "Current balance", with: "1000"
    fill_in "Interest rate (%)", with: "5"
    fill_in "Monthly payment required by your lender", with: "100"
    select "Yes", from: "Escrow or impound account?"
    fill_in "Monthly escrow amount", with: "20"
    select "Skip", from: "Pair a category (optional)"
    page.execute_script("document.querySelector('.plan-settings__actions button[type=submit]').scrollIntoView({ block: 'center' })")
    click_button "Add account"
    assert_text "Account added."

    home = @plan.accounts.find_by!(name: "Home")
    assert_current_path %r{/budgets/#{@plan.public_id}\?account=#{home.public_id}}
    assert_equal [ -1_000_000, 20_000 ], [ home.balance, home.escrow ]
    save_screenshot("m1_mortgage_added.png")

    visit edit_users_budget_account_path(@plan.public_id, home.public_id)
    page.execute_script("document.querySelector('#loan-simulator').scrollIntoView({ block: 'center' })")
    within "#loan-simulator" do
      assert_text "$100.00 Required Minimum Payment"
      assert_text "$20.00 Monthly Escrow Payment"
      assert_text "Dec 2027"
      assert_text "You have 13 payments remaining on your loan."
    end
    assert_text "This loan has no paired category, so it cannot hold a debt payment target."
    save_screenshot("m1_mortgage_simulator.png")

    # the original auto loan is untouched
    assert_equal(-9_750_000, @car.reload.balance)
  end
end
