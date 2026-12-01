require "application_system_test_case"

# #66 LOAN-08 Slice C3: Edit Account on a loan offers the Paired Plan
# Category control (Pair/Unpair) [reference, audit 2026-12-01, section 3];
# saving changes only the pairing. Synthetic data; date frozen.
class LoanPairUnpairSystemTest < ApplicationSystemTestCase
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
    @other = group.categories.create!(budget: @plan, name: "Other Cat")
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Car", "type" => "autoLoan", "balance" => -9_750_000 })
    @loan.update!(interest_rate: 6, minimum_payment: 300_000, paired_category: @cat)
  end

  teardown { travel_back }

  test "unpairing and re-pairing from Edit Account changes only the pairing" do
    visit edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    assert_select "Paired plan category", selected: "Car Cat"
    assert_text "Pairing a category helps you create realistic payoff plans"
    # Frame the control under test in the shot (reviewer note from Slice C2).
    page.execute_script("document.getElementById('account_pair_category').scrollIntoView({block: 'center'})")
    save_screenshot("c3_pairing_control.png")

    select "Not paired", from: "Paired plan category"
    click_button "Save account"
    assert_text "Account saved."
    assert_nil @loan.reload.paired_category_id

    visit edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    assert_select "Paired plan category", selected: "Not paired"
    assert_text "This loan has no paired category, so it cannot hold a debt payment target."
    page.execute_script("document.getElementById('account_pair_category').scrollIntoView({block: 'center'})")
    save_screenshot("c3_unpaired.png")

    select "Other Cat", from: "Paired plan category"
    click_button "Save account"
    assert_text "Account saved."
    assert_equal @other.id, @loan.reload.paired_category_id
    assert_equal(-9_750_000, @loan.balance)
    assert_equal 1, @loan.transactions.not_deleted.count
  end
end
