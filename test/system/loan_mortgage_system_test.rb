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
    # the escrow question stays hidden unless a mortgage is being set up
    assert_no_field "Escrow or impound account?"
    select "Auto Loan", from: "Account type"
    assert_no_field "Escrow or impound account?"
    select "Mortgage", from: "Account type"
    assert_field "Escrow or impound account?"
    assert_field "Monthly escrow amount"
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
      # [reference, captured 2026-12-01] the account page metric reads "$50.00 Escrow".
      assert_text "$20.00 Escrow"
      assert_text "Dec 2027"
      assert_text "You have 13 payments remaining on your loan."
      # [reference] the remaining total amortizes the net payment (100 - 20):
      # round(80 * 12.864) = $1,029.12, not the gross $1,286.40
      assert_text "$1,029.12"
    end
    assert_text "This loan has no paired category, so it cannot hold a debt payment target."
    save_screenshot("m1_mortgage_simulator.png")

    # in-page recalculation keeps the same net semantics: payment 150 ->
    # net 130 -> 8 payments, round(130 * 7.834558) = $1,018.49 -> Jul 2027
    assert page.evaluate_script(
      "!!window.Stimulus && !!window.Stimulus.getControllerForElementAndIdentifier(document.querySelector('#loan-simulator'),'loan-simulator')"
    )
    fill_in "Monthly Payment", with: "150"
    find("#simulator_payment").send_keys(:enter)
    within "#loan-simulator" do
      assert_text "Jul 2027"
      assert_text "You have 8 payments remaining on your loan."
      assert_text "$1,018.49"
    end

    # the original auto loan is untouched
    assert_equal(-9_750_000, @car.reload.balance)
  end

  # [engineering] the escrow-eats-payment corner: at a zero rate the net
  # payment is zero, so the simulator must show the never-note instead of
  # dividing by the net (the old code 500'd the edit page here).
  test "a zero-rate mortgage whose escrow eats the payment shows the never-note until the payment rises" do
    home = Account.open!(budget: @plan, attributes: { "name" => "Home", "type" => "mortgage", "balance" => -1_000_000 })
    home.update!(interest_rate: 0, minimum_payment: 100_000, escrow: 100_000)

    visit edit_users_budget_account_path(@plan.public_id, home.public_id)
    page.execute_script("document.querySelector('#loan-simulator').scrollIntoView({ block: 'center' })")
    within "#loan-simulator" do
      assert_text "We can't estimate a payoff date for this payment amount."
      assert_no_text "payments remaining"
      # the savings comparison stays hidden; the never-note's "Paying
      # less than this amount" wording is not the comparison.
      assert_no_text "every month"
    end

    # net 50 at 0% over $1000 -> 20 payments, first payment Dec 2026 -> Jul 2028
    assert page.evaluate_script(
      "!!window.Stimulus && !!window.Stimulus.getControllerForElementAndIdentifier(document.querySelector('#loan-simulator'),'loan-simulator')"
    )
    fill_in "Monthly Payment", with: "150"
    find("#simulator_payment").send_keys(:enter)
    within "#loan-simulator" do
      assert_text "Jul 2028"
      assert_text "You have 20 payments remaining on your loan."
      assert_no_text "We can't estimate a payoff date for this payment amount."
      assert_text "Your original payment did not pay the loan off."
      # net 50 over 20 payments: the remaining total is the net $1,000.00,
      # not the gross $3,000.00
      assert_text "$1,000.00"
      assert_no_text "$3,000.00"
      assert_no_text "Paying"
    end
    save_screenshot("m2_never_note.png")
  end
end
