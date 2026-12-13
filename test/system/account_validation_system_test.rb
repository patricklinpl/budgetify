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
    assert_button "Adjust balance", disabled: true

    field = find_field("New balance (currently $500.00)")
    field.set("450.005")
    field.send_keys(:enter)
    assert_selector "#adjustment_balance-err", text: "Use at most 2 decimal places (whole cents)"
    assert_field "New balance (currently $500.00)", with: "450.005"
    assert_button "Adjust balance", disabled: true
    assert_equal 500_000, home.reload.balance

    field.set("450.05")
    assert_button "Adjust balance", disabled: false
    click_button "Adjust balance"
    assert_text "Balance adjusted."
    assert_equal 450_050, home.reload.balance
    assert_equal [ 500_000, -49_950 ], home.transactions.not_deleted.order(:id).map(&:amount)
  end
end
