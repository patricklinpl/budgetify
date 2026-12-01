require "application_system_test_case"

# #66 LOAN-04: the Record payment form in a real browser, normal user
# interaction only. Synthetic data; dates come from the app's own clock.
class LoanPaymentSystemTest < ApplicationSystemTestCase
  setup do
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
    @loan.update!(paired_category: @cat)
    @cash = Account.open!(budget: @plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 1_000_000 })
  end

  test "recording a payment through the form updates both registers and the balances" do
    visit edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    within("#loan-payment") do
      fill_in "Amount", with: "300"
      select "Cash", from: "From account"
      fill_in "Memo", with: "November payment"
    end
    save_screenshot("b2_payment_form_filled.png")
    settled_click_button_until "Record payment"
    assert_current_path %r{/users/budgets/#{@plan.public_id}}
    assert_text "Payment recorded from Cash."
    save_screenshot("b2_payment_result_notice.png")

    visit users_budget_account_transactions_path(@plan.public_id, @cash.public_id)
    assert_current_path %r{/accounts/#{@cash.public_id}/transactions}
    assert_text "Payment: Car"
    assert_text "Car Cat"
    assert_text "November payment"
    save_screenshot("b2_cash_register.png")

    visit users_budget_account_transactions_path(@plan.public_id, @loan.public_id)
    assert_current_path %r{/accounts/#{@loan.public_id}/transactions}
    assert_text "Transfer : Cash"
    assert_text "November payment"
    save_screenshot("b2_loan_register.png")

    assert_equal(-9_700_000, @loan.reload.balance)
    assert_equal 700_000, @cash.reload.balance
    assert_equal(-300_000, @cat.reload.month_categories.sum(:activity))
  end
end
