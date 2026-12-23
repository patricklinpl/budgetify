require "application_system_test_case"

# #55 ACCT-VALID-01 and the tracked whole-cent repair gap, in a real browser
# with the real Stimulus controllers: the shared form and field primitives
# (#70) gate Add account, refuse a fraction of a cent beside the field and
# keep the typed text. Synthetic data only.
class AccountValidationSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = @user.budgets.create!(name: "Household")
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  test "Add account stays disabled until nickname, type and a whole-cent balance are given" do
    visit new_users_budget_account_path(@plan.public_id)
    assert_button "Add account", disabled: true

    fill_in "Account nickname", with: "Everyday"
    assert_button "Add account", disabled: true
    select "Checking", from: "Account type"
    assert_button "Add account", disabled: true
    fill_in "Current balance", with: "   "
    assert_button "Add account", disabled: true

    # A fraction of a cent is refused beside the field when it commits; the
    # typed text stays and Add account is disabled again.
    balance = find_field("Current balance")
    balance.set("1000.005")
    balance.send_keys(:enter)
    assert_selector "#account_balance-err", text: "Use at most 2 decimal places (whole cents)"
    assert_selector "#account_balance[aria-invalid=true]"
    assert_field "Current balance", with: "1000.005"
    assert_button "Add account", disabled: true
    assert_equal 0, @plan.accounts.count

    # Typing again clears the stale message; a whole-cent amount is accepted.
    balance.set("1000.05")
    assert_no_selector "#account_balance-err", visible: true
    assert_button "Add account", disabled: false
    click_button "Add account"
    assert_text "Account added."
    account = @plan.accounts.find_by!(name: "Everyday")
    assert_equal [ 1_000_050, [ 1_000_050 ] ], [ account.balance, account.transactions.map(&:amount) ]
  end

  test "Add account stays disabled while the current balance draft is malformed" do
    visit new_users_budget_account_path(@plan.public_id)
    fill_in "Account nickname", with: "Everyday"
    select "Checking", from: "Account type"
    balance = find_field("Current balance")
    balance.set("12,34")
    assert_field "Current balance", with: "12,34", focused: true
    save_screenshot("account-balance-draft-malformed.png")
    assert_button "Add account", disabled: true
    balance.send_keys(:enter)
    assert_selector "#account_balance-err", text: "Check commas"
    assert_button "Add account", disabled: true

    balance.set("1000.005")
    assert_field "Current balance", with: "1000.005", focused: true
    assert_button "Add account", disabled: true
    assert_equal 0, @plan.accounts.count
    assert_equal 0, @plan.transactions.count

    balance.set("1,000 + 0.05")
    assert_field "Current balance", with: "1,000 + 0.05", focused: true
    assert_no_selector "#account_balance-err", visible: true
    assert_button "Add account", disabled: false
    save_screenshot("account-balance-draft-corrected.png")
    click_button "Add account"
    assert_text "Account added."
    account = @plan.accounts.find_by!(name: "Everyday")
    assert_equal 1, @plan.accounts.count
    assert_equal [ 1_000_050, [ 1_000_050 ] ], [ account.balance, account.transactions.not_deleted.pluck(:amount) ]
    refresh
    assert_text "Working $1,000.05"
    save_screenshot("account-balance-draft-saved.png")
  end

  test "clearing a required field disables Add account again" do
    visit new_users_budget_account_path(@plan.public_id)
    fill_in "Account nickname", with: "Savings"
    select "Savings", from: "Account type"
    fill_in "Current balance", with: "100"
    assert_button "Add account", disabled: false
    fill_in "Account nickname", with: ""
    assert_button "Add account", disabled: true
    fill_in "Account nickname", with: "Savings"
    select "Choose a type", from: "Account type"
    assert_button "Add account", disabled: true
  end

  test "the tracking adjustment refuses a fraction of a cent beside the field, then records a whole-cent adjustment" do
    home = Account.open!(budget: @plan, attributes: { "name" => "Home", "type" => "otherAsset", "balance" => 500_000 })
    visit edit_users_budget_account_path(@plan.public_id, home.public_id)
    # [reference] the field holds the current balance (#405).
    assert_field "Today's Balance", with: "500.00"

    field = find_field("Today's Balance")
    field.set("450.005")
    field.send_keys(:enter)
    assert_selector "#adjustment_balance-err", text: "Use at most 2 decimal places (whole cents)"
    assert_field "Today's Balance", with: "450.005"
    assert_button "Adjust balance", disabled: true
    assert_equal 500_000, home.reload.balance

    field.set("450.05")
    assert_button "Adjust balance", disabled: false
    click_button "Adjust balance"
    assert_text "Balance adjusted."
    assert_equal 450_050, home.reload.balance
    assert_equal [ 500_000, -49_950 ], home.transactions.not_deleted.order(:id).map(&:amount)
  end

  # Verifier finding on #332: an invalid escrow hidden and disabled by the
  # type gate must not keep the form locked with no visible error.
  test "an invalid escrow hidden by switching away from Mortgage no longer blocks Add account" do
    visit new_users_budget_account_path(@plan.public_id)
    fill_in "Account nickname", with: "Hidden escrow check"
    select "Mortgage", from: "Account type"
    fill_in "Current balance", with: "1000"
    fill_in "Interest rate (%)", with: "5"
    fill_in "Monthly payment required by your lender", with: "100"
    select "Yes", from: "Escrow or impound account?"
    escrow = find_field("Monthly escrow amount")
    escrow.set("20.005")
    escrow.send_keys(:enter)
    assert_selector "#account_escrow-err", text: "Use at most 2 decimal places (whole cents)"
    assert_button "Add account", disabled: true

    select "Checking", from: "Account type"
    assert_no_field "Monthly escrow amount"
    assert_no_selector ".field__error", visible: true
    assert_button "Add account", disabled: false

    # Back to Mortgage: the escrow and its error are shown again and block.
    select "Mortgage", from: "Account type"
    assert_selector "#account_escrow-err", text: "whole cents"
    assert_button "Add account", disabled: true

    select "Checking", from: "Account type"
    click_button "Add account"
    assert_text "Account added."
    account = @plan.accounts.find_by!(name: "Hidden escrow check")
    assert_equal [ "checking", 1_000_000, nil, nil ], [ account.type, account.balance, account.escrow, account.minimum_payment ]
  end

  test "an invalid escrow hidden by switching a mortgage to Auto Loan on Edit no longer blocks Save account" do
    loan = Account.open!(budget: @plan, attributes: { "name" => "Home Mortgage", "type" => "mortgage", "balance" => -200_000_000,
      "interest_rate" => 5, "minimum_payment" => 1_500_000, "escrow" => 20_000 })
    visit edit_users_budget_account_path(@plan.public_id, loan.public_id)
    escrow = find_field("Monthly Escrow or Fee Amount")
    escrow.set("20.005")
    escrow.send_keys(:enter)
    assert_selector "#account_escrow-err", text: "Use at most 2 decimal places (whole cents)"
    assert_button "Save account", disabled: true

    select "Auto Loan", from: "Loan Type"
    assert_no_field "Monthly Escrow or Fee Amount"
    assert_no_selector ".field__error", visible: true
    assert_button "Save account", disabled: false
    click_button "Save account"
    assert_text "Account saved."
    loan.reload
    assert_equal [ "autoLoan", nil, 1_500_000 ], [ loan.type, loan.escrow, loan.minimum_payment ]
  end
end
