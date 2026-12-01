require "application_system_test_case"

# #66 LOAN-06: the Debt Payment Target click path in a real browser, normal
# user interaction only. Synthetic data; dates come from the app's own clock.
class LoanPaymentTargetSystemTest < ApplicationSystemTestCase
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

  test "creating a debt payment target from the loan page opens the paired category and the grid shows the need" do
    visit edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    page.execute_script("document.querySelector('#loan-payment-target').scrollIntoView({ block: 'center' })")
    save_screenshot("c6_loan_edit_target_section.png")
    # The link is the last control on a page barely taller than the viewport,
    # so it always rests at the viewport's bottom edge, where CDP coordinate
    # clicks are lost (harness lost-click traces: rect 284,1222 in a
    # 1400x1257 viewport). Dispatch the same click in-page instead.
    link = find_link("Create Debt Payment Target")
    page.execute_script("arguments[0].click()", link.native)
    assert_current_path %r{/categories/#{@cat.public_id}/target}
    assert_text "DEBT PAYMENT TARGET"
    save_screenshot("c6_target_editor.png")

    # wait for the field controller before typing: the submit stays disabled
    # until it has wired the input events (same sync as the target system test)
    assert_selector "[data-controller~=field][data-field-ready=true]"
    fill_in "Pay every month", with: "400"
    assert_button "Create target", disabled: false
    settled_click_button_until "Create target"
    assert_text "Target saved."
    assert_text "$400.00 every month"
    save_screenshot("c6_target_saved.png")

    visit users_budget_path(@plan.public_id)
    assert_text "$0.00 assigned of $400.00 monthly payment"
    assert_text "$400.00 more needed this month"
    save_screenshot("c6_grid_need.png")
  end
end
