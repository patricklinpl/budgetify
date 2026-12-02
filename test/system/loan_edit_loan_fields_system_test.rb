require "application_system_test_case"

# #66 LOAN-08 Slice C1: Edit Account on a loan takes the interest rate,
# minimum monthly payment and (mortgages only) the monthly escrow or fee
# amount, applying with no options dialog while the payoff figures
# recompute. [reference] audit 2026-12-01, section 3. Synthetic data; date
# frozen for determinism.
class LoanEditLoanFieldsSystemTest < ApplicationSystemTestCase
  setup do
    travel_to Date.new(2026, 12, 1)
    @user = users(:one)
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    @plan = @user.budgets.create!(name: "Household")
    group = @plan.category_groups.create!(name: "Wants")
    @cat = group.categories.create!(budget: @plan, name: "Car Cat")
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Car", "type" => "autoLoan", "balance" => -9_750_000 })
    @loan.update!(interest_rate: 6, minimum_payment: 300_000, paired_category: @cat)
    # The reference loan was opened 2026-11-23, anchoring the simulator's
    # first payment to December.
    @loan.transactions.update_all(date: Date.new(2026, 11, 23))
    MonthlyTarget.set_debt!(@cat, 400_000, month: Date.new(2026, 12, 1))
  end

  teardown { travel_back }

  test "editing rate and minimum applies at once and recomputes the payoff figures" do
    visit edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    assert_field "Interest rate (%)", with: "6"
    assert_field "Minimum monthly payment", with: "300.00"
    assert_no_field "Monthly Escrow or Fee Amount"
    assert_text "Feb 2029"
    save_screenshot("c1_edit_form_prefilled.png")

    fill_in "Interest rate (%)", with: "7"
    fill_in "Minimum monthly payment", with: "350"
    click_button "Save account"
    assert_text "Account saved."
    assert_equal BigDecimal("7"), @loan.reload.interest_rate
    assert_equal 350_000, @loan.minimum_payment

    visit edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    assert_field "Interest rate (%)", with: "7"
    assert_field "Minimum monthly payment", with: "350.00"
    # [reference] Payoff Date tracks the paired $400 target: Feb 2029 both
    # before and after; the savings figures recompute to 4 months sooner
    # and the per-plan-rounded difference matches the captured $123.61
    # exactly (see the integration test).
    assert_text "Feb 2029"
    within("#loan-simulator") { assert_text "4 months" }
    save_screenshot("c1_recomputed_after_edit.png")
    page.execute_script("document.querySelector('#loan-simulator').scrollIntoView({block: 'start'})")
    save_screenshot("c1_simulator_recomputed.png")
  end

  test "a mortgage edit shows and saves the monthly escrow or fee amount" do
    home = Account.open!(budget: @plan, attributes: { "name" => "Home", "type" => "mortgage", "balance" => -1_000_000 })
    home.update!(interest_rate: 5, minimum_payment: 100_000, escrow: 20_000)
    visit edit_users_budget_account_path(@plan.public_id, home.public_id)
    assert_field "Monthly Escrow or Fee Amount", with: "20.00"
    save_screenshot("c1_mortgage_escrow_field.png")

    fill_in "Monthly Escrow or Fee Amount", with: "25"
    click_button "Save account"
    assert_text "Account saved."
    assert_equal 25_000, home.reload.escrow
  end

  # #66 LOAN-08 escrow on subtype switch [reference, captured 2026-12-01]:
  # "Monthly Escrow or Fee Amount" appears only for Mortgage (with the
  # explainer), a typed value persists across in-dialog subtype switches,
  # and the save adds the "$50.00 Escrow" metric plus the
  # "-$50.00 Escrow Held / Set aside by your lender" line and folds the
  # balance (9,750 -> 9,800).
  test "the escrow field follows the in-dialog subtype switch and the save adds the Escrow Held line [reference]" do
    visit edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    assert_no_field "Monthly Escrow or Fee Amount"

    select "Mortgage", from: "Loan Type"
    assert_field "Monthly Escrow or Fee Amount"
    assert_text "This would only apply if your bank collects your property taxes on behalf of your city or if it collects other fees as part of your payment."

    fill_in "Monthly Escrow or Fee Amount", with: "50"
    # a typed value persists across in-dialog subtype switches
    select "Auto Loan", from: "Loan Type"
    assert_no_field "Monthly Escrow or Fee Amount"
    select "Mortgage", from: "Loan Type"
    assert_field "Monthly Escrow or Fee Amount", with: "50"
    save_screenshot("e_escrow_field_mortgage.png")

    click_button "Save account"
    assert_text "Account saved."
    @loan.reload
    assert_equal [ "mortgage", 50_000, -9_800_000 ], [ @loan.type, @loan.escrow, @loan.balance ]

    visit edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    page.execute_script("document.querySelector('#loan-simulator').scrollIntoView({ block: 'center' })")
    within "#loan-simulator" do
      assert_text "$50.00 Escrow"
    end
    save_screenshot("e_escrow_metric.png")

    visit users_budget_account_transactions_path(@plan.public_id, @loan.public_id)
    # an outflow on a liability register shows positive, like Starting
    # Balance $9,750.00 above it; the sidebar fold carried the balance
    # to -$9,800.00 (asserted on the account itself above)
    assert_text "Escrow Held"
    assert_text "Set aside by your lender"
    assert_text "$50.00"
    save_screenshot("e_escrow_held_line.png")
  end
end
