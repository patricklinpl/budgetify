require "application_system_test_case"

# #66 LOAN-08 Slice E: closing a loan with a balance shows the reference
# prompt ("Before you can close this account, the balance will have to be
# zeroed out. An adjustment transaction will be created for $X.") with
# "Adjust Balance & Close"; reopening returns the loan at zero. [reference,
# audit 2026-12-01, section 4]. Synthetic data; date frozen.
class LoanCloseReopenSystemTest < ApplicationSystemTestCase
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
  end

  teardown { travel_back }

  test "closing a balanced loan asks, zeroes it, and reopening keeps it at zero" do
    visit edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    click_button "Close account"
    assert_selector "dialog#dlg-close-loan[open]"
    within "dialog#dlg-close-loan" do
      assert_text "Before you can close this account, the balance will have to be zeroed out. An adjustment transaction will be created for $9,750.00."
      page.execute_script("document.getElementById('dlg-close-loan').scrollIntoView({block: 'center'})")
      save_screenshot("e_close_prompt.png")
      click_button "Cancel"
    end
    assert_no_selector "dialog#dlg-close-loan[open]"
    assert_not @loan.reload.closed

    click_button "Close account"
    within "dialog#dlg-close-loan" do
      click_button "Adjust Balance & Close"
    end
    assert_text "Account closed."
    @loan.reload
    assert @loan.closed
    assert_equal 0, @loan.balance
    row = @loan.transactions.not_deleted.order(:id).last
    assert_equal Account::ADJUSTMENT_PAYEE_NAME, row.payee.name
    assert_equal 9_750_000, row.amount

    visit edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    page.execute_script("document.querySelector('.plan-settings__fresh h2')?.scrollIntoView({block: 'start'})")
    save_screenshot("e_closed_reopen.png")
    click_button "Reopen account"
    assert_text "Account reopened at zero."
    @loan.reload
    assert_not @loan.closed
    assert_equal 0, @loan.balance
  end
end
