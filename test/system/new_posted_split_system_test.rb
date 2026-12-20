require "application_system_test_case"

class NewPostedSplitSystemTest < ApplicationSystemTestCase
  test "split directly from Add Transaction, save once, and undo from the register" do
    user = users(:one)
    plan = PlanLifecycle.create_plan(user, name: "Direct split proof")
    account = Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 1_030_000 })
    group = plan.category_groups.create!(name: "Everyday")
    categories = [ "Groceries (demo)", "Dining out (demo)", "Vacation (demo)" ]
    categories.each { |name| group.categories.create!(budget: plan, name: name) }
    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit users_budget_account_transactions_path(plan.public_id, account.public_id)
    click_link "Add Transaction", exact: true
    assert_selector "[data-controller~=field][data-field-ready=true]", minimum: 2
    fill_in "Payee", with: "Synthetic Merchant"
    fill_in "Memo", with: "Three-way proof"
    fill_in "Outflow", with: "30.00"
    page.driver.browser.logs.get(:browser) # Scope to the split flow, not login or Add Transaction.
    select "Split (Multiple Categories)", from: "Category"
    assert_text "Add split transaction"
    assert_field "Payee", with: "Synthetic Merchant"
    assert_field "Memo", with: "Three-way proof"
    assert_field "Total outflow", with: "30.00"
    assert_equal 1_030_000, account.reload.balance
    assert_not plan.transactions.exists?(memo: "Three-way proof")

    categories.zip(%w[10.00 15.00 5.00]).each_with_index do |(category, amount), index|
      within("fieldset.split-editor__row", text: "Row #{index + 1}") do
        select category, from: "Category"
        fill_in "Outflow", with: amount
      end
      if index == 1
        settled_click_button "Add another split", exact: true
        assert_selector "fieldset.split-editor__row", count: 3
        assert_equal 1_030_000, account.reload.balance
      end
    end
    settled_click_button "Save", exact: true
    assert_text "Split saved."
    assert_text "Synthetic Merchant"
    assert_equal 1_000_000, account.reload.balance
    assert_equal 3, plan.transactions.find_by!(memo: "Three-way proof").sub_transactions.not_deleted.count
    settled_click_button "Undo", exact: true
    assert_no_text "Synthetic Merchant"
    assert_equal 1_030_000, account.reload.balance
    browser_errors = page.driver.browser.logs.get(:browser).select { |entry| entry.level == "SEVERE" }
    assert_empty browser_errors.map(&:message), "The split flow logged a browser console error"
  end
end
