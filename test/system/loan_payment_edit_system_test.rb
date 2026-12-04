require "application_system_test_case"

# #66 LOAN-08: Edit Payment / Delete Payment for a recorded loan payment, in
# a real browser, normal user interaction only. [reference] audit 2026-12-01:
# a payment row on the loan's activity opens Edit Payment; saving syncs the
# counterpart row in the source register; Delete Payment removes the payment
# immediately, without a second confirmation, reversing both sides. Synthetic
# data; date frozen for determinism.
class LoanPaymentEditSystemTest < ApplicationSystemTestCase
  setup do
    travel_to Date.new(2026, 12, 1)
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
    @cash = Account.open!(budget: @plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 1_000_000 })
    @savings = Account.open!(budget: @plan, attributes: { "name" => "Savings", "type" => "savings", "balance" => 2_000_000 })
    @loan.record_loan_payment!(from_account: @cash, amount: 50_000, date: Date.current, memo: "first", request_id: SecureRandom.uuid)
    @loan.reload
    @mirror = @loan.transactions.find_by!(memo: "first")
    @source = @mirror.transfer_transaction
  end

  teardown { travel_back }

  test "editing a payment syncs both sides, Undo reverts the whole move, Delete removes it without a confirmation" do
    assert_equal(-10_000_000, @loan.balance)
    assert_equal(950_000, @cash.reload.balance)

    visit users_budget_account_transactions_path(@plan.public_id, @loan.public_id)
    within("tr", text: "first") { settled_click_link "Edit", name: "Edit payment link" }
    assert_current_path %r{/loan_payments/#{@mirror.public_id}/edit}
    assert_text "EDIT PAYMENT"
    assert_field "Amount", with: "50.00"
    save_screenshot("d8_edit_payment.png")

    # Amount 50 -> 60, memo change, From account Cash -> Savings: one save.
    fill_in "Amount", with: "60"
    fill_in "Memo", with: "first edited"
    select "Savings", from: "From account"
    click_button "Save"
    assert_current_path %r{/accounts/#{@loan.public_id}/transactions}
    assert_text "Payment saved."
    assert_equal(-9_990_000, @loan.reload.balance)
    assert_equal(1_000_000, @cash.reload.balance)
    assert_equal(1_940_000, @savings.reload.balance)
    assert_equal(-60_000, @source.reload.amount)
    assert_equal(@savings.id, @source.account_id)
    assert_equal(60_000, @mirror.reload.amount)
    assert_equal("first edited", @mirror.memo)
    # The mirror followed the move: its transfer account and payee point at
    # the new source account (review defect: a stale Cash link 404'd every
    # later edit or delete of the moved payment).
    assert_equal @savings.id, @mirror.transfer_account_id
    assert_equal @savings.transfer_payee.id, @mirror.payee_id
    save_screenshot("d8_payment_saved.png")

    # Undo reverts the whole save, including the account move (the save's
    # redirect keeps the history; a fresh visit would drop it, by design).
    click_button "Undo"
    assert_text "Undid the transaction edit."
    assert_equal(-10_000_000, @loan.reload.balance)
    assert_equal(950_000, @cash.reload.balance)
    assert_equal(2_000_000, @savings.reload.balance)
    assert_equal(-50_000, @source.reload.amount)
    assert_equal(@cash.id, @source.account_id)
    assert_equal("first", @source.memo)
    assert_equal @cash.id, @mirror.reload.transfer_account_id
    save_screenshot("d8_payment_move_undone.png")

    # Redo reapplies it, including the move.
    click_button "Redo"
    assert_text "Redid the transaction edit."
    assert_equal(-9_990_000, @loan.reload.balance)
    assert_equal(1_000_000, @cash.reload.balance)
    assert_equal(1_940_000, @savings.reload.balance)
    assert_equal(@savings.id, @source.reload.account_id)
    assert_equal @savings.id, @mirror.reload.transfer_account_id

    # The counterpart moved to the savings register with the payment payee.
    visit users_budget_account_transactions_path(@plan.public_id, @savings.public_id)
    assert_text "Payment: Car"
    assert_text "$60.00"
    save_screenshot("d8_savings_register.png")

    # The moved payment still opens Edit Payment (was a 404 before the fix)
    # and deletes immediately, no confirmation page, both sides reversing.
    visit users_budget_account_transactions_path(@plan.public_id, @loan.public_id)
    assert_text "$60.00"
    save_screenshot("d8_payment_before_delete.png")
    within("tr", text: "first edited") { settled_click_link "Edit", name: "Edit payment link" }
    assert_current_path %r{/loan_payments/#{@mirror.public_id}/edit}
    assert_text "EDIT PAYMENT"
    assert page.has_select?("From account", selected: "Savings")
    click_button "Delete Payment"
    assert_current_path %r{/accounts/#{@loan.public_id}/transactions}
    assert_text "Payment deleted."
    assert_no_text "$60.00"
    assert @mirror.reload.deleted?
    assert @source.reload.deleted?
    assert_equal(-10_000_000, @loan.reload.balance)
    assert_equal(1_000_000, @cash.reload.balance)
    assert_equal(2_000_000, @savings.reload.balance)
    save_screenshot("d8_payment_deleted.png")

    # Reload confirms the delete persists.
    visit users_budget_account_transactions_path(@plan.public_id, @loan.public_id)
    assert_no_text "first edited"
    assert_equal "Savings", @source.reload.account.name
  end

  test "an invalid amount keeps the editor and changes nothing" do
    visit users_budget_account_transactions_path(@plan.public_id, @loan.public_id)
    within("tr", text: "first") { settled_click_link "Edit", name: "Edit payment link" }
    fill_in "Amount", with: "abc"
    click_button "Save"
    assert_text "The payment was not changed."
    assert_text "Enter an amount above zero, such as 20.00."
    assert_equal(-10_000_000, @loan.reload.balance)
    assert_equal(950_000, @cash.reload.balance)
    assert_equal(-50_000, @source.reload.amount)
  end
end
