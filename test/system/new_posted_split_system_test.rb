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
  test "new split mismatch offers the captured Auto-Distribute step before saving" do
    user = users(:one)
    plan = PlanLifecycle.create_plan(user, name: "New split distribution proof")
    account = Account.open!(budget: plan, attributes: { "name" => "AUD Checking", "type" => "checking", "balance" => 989_000 })
    group = plan.category_groups.create!(name: "Spending examples")
    groceries = group.categories.create!(budget: plan, name: "Groceries")
    vacation = group.categories.create!(budget: plan, name: "Vacation")
    snapshot = -> { [ account.reload.balance, plan.reload.server_knowledge, plan.transactions.count, SubTransaction.where(transaction_id: plan.transactions.select(:id)).count, UndoStep.where(budget: plan).count ] }
    original = snapshot.call
    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    path = users_budget_account_transactions_path(plan.public_id, account.public_id)
    visit path
    click_link "Add Transaction", exact: true
    assert_selector "[data-controller~=field][data-field-ready=true]", minimum: 2
    fill_in "Payee", with: "AUD Store"
    fill_in "Memo", with: "AUD split auto"
    fill_in "Outflow", with: "30.00"
    select "Split (Multiple Categories)", from: "Category"
    assert_text "Add split transaction"
    assert_no_button "Auto-Distribute"
    assert_field "Total outflow", with: "30.00"
    find("#split_rows_0_category_id option[value='#{groceries.public_id}']").select_option
    find("#split_rows_1_category_id option[value='#{vacation.public_id}']").select_option
    fill_in "split_rows_0_outflow", with: "20.00"
    fill_in "split_rows_1_outflow", with: "5.00"
    settled_click_button "Save", exact: true
    assert_text(/split rows (?:do|did) not add up to the total/)
    assert_field "Total outflow", with: "30.00"
    assert_field "split_rows_0_outflow", with: "20.00"
    assert_field "split_rows_1_outflow", with: "5.00"
    assert_equal original, snapshot.call
    capture_split("mismatch")
    assert_button "Auto-Distribute", disabled: false
    unhide = -> { page.document.has_no_selector?("html[data-hide-amounts]", visible: :all, wait: 0) }
    open_plan_menu
    within("#plan-menu") do
      settled_click_button_until("Hide Amounts") { page.document.has_selector?("#hide-amounts-dialog[open]", wait: 0) }
    end
    within("#hide-amounts-dialog") do
      settled_click_button_until("Continue") { page.document.has_no_selector?("#hide-amounts-dialog[open]", visible: :all, wait: 0) }
    end
    assert_button "Auto-Distribute", disabled: true
    assert_selector ".split-editor__mismatch dd", exact_text: "•••••", count: 3
    assert_equal original, snapshot.call
    open_plan_menu
    within("#plan-menu") { settled_click_button_until("Unhide Amounts", &unhide) }
    assert_button "Auto-Distribute", disabled: false
    assert_field "split_rows_0_outflow", with: "20.00"
    assert_field "split_rows_1_outflow", with: "5.00"
    page.execute_script("window.newSplitPreviewDocument = true")
    settled_click_button "Auto-Distribute"
    assert_text "Split amounts distributed. Nothing is saved until you press Save."
    assert page.evaluate_script("window.newSplitPreviewDocument")
    assert_field "split_rows_0_outflow", with: "24.00"
    assert_field "split_rows_1_outflow", with: "6.00"
    assert_field "Total outflow", with: "30.00"
    assert_field "Payee", with: "AUD Store"
    assert_field "Memo", with: "AUD split auto"
    assert_equal original, snapshot.call
    capture_split("preview")
    settled_click_button "Save", exact: true
    assert_text "Split saved."
    assert_equal 959_000, account.reload.balance
    posted = plan.transactions.not_deleted.find_by!(memo: "AUD split auto")
    assert_equal(-30_000, posted.amount)
    assert_equal [ [ -24_000, groceries.id ], [ -6_000, vacation.id ] ], posted.sub_transactions.not_deleted.order(:id).pluck(:amount, :category_id)
    assert_equal 1, plan.transactions.not_deleted.where(memo: "AUD split auto").count
    assert_equal original[4] + 1, UndoStep.where(budget: plan, undone: false).count
    capture_split("saved", editor: false)
    settled_click_button "Undo", exact: true
    assert_no_text "AUD split auto"
    assert_predicate posted.reload, :deleted?
    assert_equal 0, posted.sub_transactions.not_deleted.count
    assert_equal 989_000, account.reload.balance
    assert_equal 0, UndoStep.where(budget: plan, undone: false).count
  end

  test "new split mismatch offers the captured Adjust Manually step before saving" do
    user = users(:one)
    plan = PlanLifecycle.create_plan(user, name: "New split manual adjustment proof")
    account = Account.open!(budget: plan, attributes: { "name" => "AUD Checking", "type" => "checking", "balance" => 959_000 })
    group = plan.category_groups.create!(name: "Spending examples")
    groceries = group.categories.create!(budget: plan, name: "Groceries")
    vacation = group.categories.create!(budget: plan, name: "Vacation")
    snapshot = -> { [ account.reload.balance, plan.reload.server_knowledge, plan.transactions.count, SubTransaction.where(transaction_id: plan.transactions.select(:id)).count, UndoStep.where(budget: plan).count ] }
    original = snapshot.call
    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    path = users_budget_account_transactions_path(plan.public_id, account.public_id)
    visit path
    click_link "Add Transaction", exact: true
    assert_selector "[data-controller~=field][data-field-ready=true]", minimum: 2
    fill_in "Payee", with: "AUD Store"
    fill_in "Memo", with: "AUD split manual"
    fill_in "Outflow", with: "30.00"
    select "Split (Multiple Categories)", from: "Category"
    assert_text "Add split transaction"
    assert_no_button "Auto-Distribute"
    assert_field "Total outflow", with: "30.00"
    find("#split_rows_0_category_id option[value='#{groceries.public_id}']").select_option
    find("#split_rows_1_category_id option[value='#{vacation.public_id}']").select_option
    fill_in "split_rows_0_outflow", with: "20.00"
    fill_in "split_rows_1_outflow", with: "5.00"
    settled_click_button "Save", exact: true
    assert_text(/split rows (?:do|did) not add up to the total/)
    assert_field "Total outflow", with: "30.00"
    assert_field "split_rows_0_outflow", with: "20.00"
    assert_field "split_rows_1_outflow", with: "5.00"
    assert_equal original, snapshot.call
    assert_equal 959_000, account.reload.balance
    assert_text "Remainder"
    assert_button "Auto-Distribute"
    capture_split("manual-mismatch")
    assert_button "Adjust Manually", exact: true
    settled_click_button "Adjust Manually", exact: true
    assert_no_selector ".split-editor__mismatch"
    assert_no_button "Adjust Manually"
    assert_no_button "Auto-Distribute"
    assert_no_button "Update Total"
    assert_text "Amount remaining to assign: $5.00"
    assert_field "Payee", with: "AUD Store"
    assert_field "Memo", with: "AUD split manual"
    assert_field "Total outflow", with: "30.00"
    assert_field "split_rows_0_outflow", with: "20.00"
    assert_field "split_rows_1_outflow", with: "5.00"
    assert_equal original, snapshot.call
    capture_split("manual-remainder", editor: false)

    open_plan_menu
    within("#plan-menu") do
      settled_click_button_until("Hide Amounts") { page.document.has_selector?("#hide-amounts-dialog[open]", wait: 0) }
    end
    within("#hide-amounts-dialog") do
      settled_click_button_until("Continue") { page.document.has_no_selector?("#hide-amounts-dialog[open]", visible: :all, wait: 0) }
    end
    assert_text "Amount remaining to assign: •••••"
    assert_no_text "Amount remaining to assign: $5.00"
    assert_selector "#split_rows_1_outflow[readonly]"
    open_plan_menu
    within("#plan-menu") do
      settled_click_button_until("Unhide Amounts") { page.document.has_no_selector?("html[data-hide-amounts]", visible: :all, wait: 0) }
    end
    assert_text "Amount remaining to assign: $5.00"
    fill_in "split_rows_1_outflow", with: "10.00"
    assert_text "Amount remaining to assign: $0.00"
    assert_equal original, snapshot.call

    settled_click_button "Save", exact: true
    assert_text "Split saved."
    assert_equal 929_000, account.reload.balance
    posted = plan.transactions.not_deleted.find_by!(memo: "AUD split manual")
    assert_equal(-30_000, posted.amount)
    assert_equal [ [ -20_000, groceries.id ], [ -10_000, vacation.id ] ], posted.sub_transactions.not_deleted.order(:id).pluck(:amount, :category_id)
    assert_equal 1, plan.transactions.not_deleted.where(memo: "AUD split manual").count
    assert_equal original[4] + 1, UndoStep.where(budget: plan, undone: false).count
    capture_split("manual-saved", editor: false)
    settled_click_button "Undo", exact: true
    assert_no_text "AUD split manual"
    assert_predicate posted.reload, :deleted?
    assert_equal 0, posted.sub_transactions.not_deleted.count
    assert_equal 959_000, account.reload.balance
    assert_equal 0, UndoStep.where(budget: plan, undone: false).count
  end

  private
    def open_plan_menu
      settled_click_button_until("plan-menu-trigger") { page.has_selector?("#plan-menu:not([hidden])", wait: 0) }
    end

    def capture_split(name, editor: true)
      dir = ENV["SPLIT_CREATE_PROOF"]
      return unless dir

      find(".plan-settings__actions").execute_script("this.scrollIntoView({block: 'end'})") if editor
      FileUtils.mkdir_p(dir)
      page.save_screenshot(File.join(dir, "#{name}.png"))
    end
end
