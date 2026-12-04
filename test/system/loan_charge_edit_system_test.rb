require "application_system_test_case"

# #66 LOAN-07: Edit Charge / Delete Charge in a real browser, normal user
# interaction only. [reference] audit 2026-11-23: an existing fee20 opens
# Edit Charge; saving 21 moves the debt 9750->9751; Delete Charge removes a
# row immediately without a second confirmation; a reload keeps the original
# fee and drops the deleted row. Synthetic data; date frozen for determinism.
class LoanChargeEditSystemTest < ApplicationSystemTestCase
  setup do
    travel_to Date.new(2026, 11, 30)
    @user = users(:one)
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    @plan = @user.budgets.create!(name: "Pay plan")
    group = @plan.category_groups.create!(name: "Wants")
    @cat = group.categories.create!(budget: @plan, name: "Car Cat")
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Car", "type" => "autoLoan", "balance" => -10_000_000 })
    @loan.update!(interest_rate: 6, minimum_payment: 300_000, paired_category: @cat)
    @loan.record_loan_activity!(kind: "fee", amount: 20_000, date: Date.current, memo: "orig fee")
    @loan.reload
  end

  teardown { travel_back }

  test "editing a charge moves the debt and Delete Charge removes a row without a confirmation" do
    fee = @loan.transactions.find_by!(loan_kind: "fee")
    visit users_budget_account_transactions_path(@plan.public_id, @loan.public_id)
    find("a[aria-label='Edit charge #{fee.date.iso8601} fee orig fee']").click
    assert_current_path %r{/loan_charges/#{fee.public_id}/edit}
    assert_text "EDIT CHARGE"
    save_screenshot("c7_edit_charge.png")

    fill_in "Amount", with: "21"
    click_button "Save"
    assert_current_path %r{/accounts/#{@loan.public_id}/transactions}
    assert_text "Charge saved."
    assert_equal(-10_021_000, @loan.reload.balance)
    assert_equal(-21_000, fee.reload.amount)
    save_screenshot("c7_charge_saved.png")

    # reopen persists 21; restoring 20 returns the debt
    find("a[aria-label='Edit charge #{fee.date.iso8601} fee orig fee']").click
    assert_field "Amount", with: "21.00"
    fill_in "Amount", with: "20"
    click_button "Save"
    assert_text "Charge saved."
    assert_equal(-10_020_000, @loan.reload.balance)

    # a disposable fee deletes immediately, no confirmation page
    @loan.record_loan_activity!(kind: "fee", amount: 1_110, date: Date.current, memo: "disposable")
    disposable = @loan.transactions.find_by!(memo: "disposable")
    assert_equal(-10_021_110, @loan.reload.balance)
    visit users_budget_account_transactions_path(@plan.public_id, @loan.public_id)
    assert_text "$1.11"
    save_screenshot("c7_charge_before_delete.png")
    find("a[aria-label='Edit charge #{disposable.date.iso8601} fee disposable']").click
    click_button "Delete Charge"
    assert_current_path %r{/accounts/#{@loan.public_id}/transactions}
    assert_text "Charge deleted."
    assert_no_text "$1.11"
    assert disposable.reload.deleted?
    assert_equal(-10_020_000, @loan.reload.balance)
    save_screenshot("c7_charge_deleted.png")

    # reload confirms: the original fee20 is retained, the disposable row is absent
    visit users_budget_account_transactions_path(@plan.public_id, @loan.public_id)
    assert_text "orig fee"
    assert_no_text "disposable"
    assert_equal(-20_000, fee.reload.amount)
  end
end
