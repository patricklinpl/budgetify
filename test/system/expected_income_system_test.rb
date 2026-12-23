require "application_system_test_case"

# #413 Expected Income. [reference] fixtures/undocumented/expected_income/:
# save 2,500.00, change to 1,800.00, Cancel keeps the saved value, and Undo
# becomes enabled after a save. [engineering] Enter saves, Escape cancels and
# focus returns to the button.
class ExpectedIncomeSystemTest < ApplicationSystemTestCase
  test "save, edit, cancel, Escape and Undo" do
    travel_to Date.new(2026, 12, 14) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Income plan")
      group = plan.category_groups.create!(name: "Everyday")
      dining = group.categories.create!(budget: plan, name: "Sample dining")
      MonthlyTarget.set!(dining, 12_000, month: Date.new(2026, 12, 1))
      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit users_budget_path(plan.public_id)
      assert_selector "#expected-income[data-popover-ready]"

      find("#expected-income-trigger", text: "Enter your expected income").click
      assert_field "Expected Income", with: "0.00"
      fill_in "Expected Income", with: "2500"
      click_button "Save"
      assert_selector ".shell-panel-row", text: /Expected Income\s*\$2,500\.00/
      assert_selector "#expected-income-trigger", text: "Edit your income"
      assert_equal 2_500_000, plan.reload.expected_income
      assert_selector "button:not([disabled])", text: "Undo"

      find("#expected-income-trigger").click
      assert_field "Expected Income", with: "2500.00"
      fill_in "Expected Income", with: "1800"
      page.execute_script("window.expectedIncomeCancelPage = true")
      assert_no_difference -> { UndoStep.where(budget: plan).count } do
        find("#expected-income button", text: "Cancel").click
        assert_no_selector "#expected-income-panel", visible: :visible
        assert_equal 2_500_000, plan.reload.expected_income
      end
      assert_no_selector "#expected-income-panel", visible: :visible
      assert_equal "expected-income-trigger", page.evaluate_script("document.activeElement.id")
      assert_selector ".shell-panel-row", text: /Expected Income\s*\$2,500\.00/

      find("#expected-income-trigger").click
      assert page.evaluate_script("window.expectedIncomeCancelPage"), "Cancel replaced the page"
      assert_field "Expected Income", with: "2500.00"
      fill_in "Expected Income", with: "1800"
      page.send_keys(:escape)
      assert_no_selector "#expected-income-panel", visible: :visible
      assert_equal "expected-income-trigger", page.evaluate_script("document.activeElement.id")
      assert_equal 2_500_000, plan.reload.expected_income

      find("#expected-income-trigger").click
      assert_field "Expected Income", with: "2500.00"
      fill_in "Expected Income", with: "1,800.00"
      page.send_keys(:enter)
      assert_selector ".shell-panel-row", text: /Expected Income\s*\$1,800\.00/
      assert_equal 1_800_000, plan.reload.expected_income

      find("#expected-income-trigger").click
      fill_in "Expected Income", with: "abc"
      click_button "Save"
      assert_selector "#expected-income-panel .field__error", text: /Use numbers.*Nothing was changed\./
      assert_field "Expected Income", with: "abc"
      assert_equal 1_800_000, plan.reload.expected_income

      assert_no_difference -> { UndoStep.where(budget: plan).count } do
        find("#expected-income button", text: "Cancel").click
        assert_no_selector "#expected-income-panel", visible: :visible
        assert_equal 1_800_000, plan.reload.expected_income
      end
      find("#expected-income-trigger").click
      assert_field "Expected Income", with: "1800.00"
      assert_no_selector "#expected-income-panel .field__error"
      assert_no_selector "#expected_income_amount[aria-invalid]"
      find("#expected-income button", text: "Cancel").click
      click_button "Undo"
      assert_selector ".shell-panel-row", text: /Expected Income\s*\$2,500\.00/
      assert_equal 2_500_000, plan.reload.expected_income
    end
  end

  test "an unchanged save keeps the existing Undo step usable" do
    travel_to Date.new(2026, 12, 14) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Income no-op")
      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit users_budget_path(plan.public_id)
      assert_selector "#expected-income[data-popover-ready]"
      find("#expected-income-trigger").click
      fill_in "Expected Income", with: "2500"
      mark_document_for_click_effect
      within("#expected-income-panel") { settled_click_button "Save" }
      assert click_took_effect?, "Initial save did not load the new document"
      assert_selector ".shell-panel-row", text: /Expected Income\s*\$2,500\.00/
      assert_selector "button:not([disabled])", text: "Undo"
      steps = UndoStep.where(budget: plan)
      earlier_step = steps.sole.id

      find("#expected-income-trigger").click
      assert_field "Expected Income", with: "2500.00"
      mark_document_for_click_effect
      within("#expected-income-panel") { settled_click_button "Save" }
      assert click_took_effect?, "Unchanged save did not load the new document"
      assert_selector ".shell-panel-row", text: /Expected Income\s*\$2,500\.00/
      assert_equal 2_500_000, plan.reload.expected_income
      assert_equal [ earlier_step ], steps.pluck(:id)
      assert_selector "button:not([disabled])", text: "Undo"

      settled_click_button "Undo", exact: true
      assert_selector "#expected-income-trigger", text: "Enter your expected income"
      assert_equal 0, plan.reload.expected_income
      assert steps.find(earlier_step).undone?
    end
  end

  test "Hide Amounts masks the value and locks the field, and the editor works at phone width" do
    travel_to Date.new(2026, 12, 14) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Income mask")
      plan.update_columns(expected_income: 2_500_000)
      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit users_budget_path(plan.public_id)
      page.execute_script("window.localStorage.setItem('budgetify.hideAmounts', 'on')")
      visit users_budget_path(plan.public_id)
      assert_selector ".shell-panel-row", text: /Expected Income\s*•••••/
      assert_no_text "$2,500.00"
      find("#expected-income-trigger").click
      assert_selector "#expected_income_amount[readonly]"
      page.execute_script("window.localStorage.removeItem('budgetify.hideAmounts')")
      page.driver.browser.manage.window.resize_to(390, 844)
      visit users_budget_path(plan.public_id)
      find("#expected-income-trigger").click
      assert_selector "#expected-income-panel", visible: :visible
      panel = page.evaluate_script("(function(){var r=document.getElementById('expected-income-panel').getBoundingClientRect();return [r.left,r.right]})()")
      assert_operator panel.first, :>=, 0
      assert_operator panel.last, :<=, page.evaluate_script("document.documentElement.clientWidth")
    end
  end

  test "Fresh Start copies expected income once and later edits stay in the new plan" do
    travel_to Date.new(2026, 12, 15) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Income Fresh Start")
      Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 110_000 })
      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit users_budget_path(plan.public_id)
      assert_selector "#expected-income[data-popover-ready]"
      find("#expected-income-trigger").click
      fill_in "Expected Income", with: "2500"
      mark_document_for_click_effect
      within("#expected-income-panel") { settled_click_button "Save" }
      assert click_took_effect?, "Expected Income save did not load the new document"
      assert_selector ".shell-panel-row", text: /Expected Income\s*\$2,500\.00/

      visit settings_users_budget_path(plan.public_id)
      assert_selector "[data-controller~=dialog][data-dialog-ready]"
      settled_click_button "Fresh Start…"
      within("dialog[open]") do
        fill_in "New Plan Name", with: "Income Fresh Start"
        settled_click_button "Create fresh plan"
      end
      assert_text "Fresh Start created a new plan"
      fresh = user.budgets.where(name: "Income Fresh Start").sole
      assert_not_equal plan.public_id, fresh.public_id
      assert_current_path users_budget_path(fresh.public_id)
      assert_selector ".shell-panel-row", text: /Expected Income\s*\$2,500\.00/
      assert_equal [ 0, 110_000 ], [ fresh.accounts.not_deleted.find_by!(name: "Checking").balance, plan.reload.accounts.not_deleted.find_by!(name: "Checking").balance ]

      find("#expected-income-trigger").click
      fill_in "Expected Income", with: "1800"
      mark_document_for_click_effect
      within("#expected-income-panel") { settled_click_button "Save" }
      assert click_took_effect?, "Expected Income save did not load the new document"
      assert_selector ".shell-panel-row", text: /Expected Income\s*\$1,800\.00/
      visit users_budget_path(plan.public_id)
      assert_selector ".shell-panel-row", text: /Expected Income\s*\$2,500\.00/
      assert_equal 2_500_000, plan.reload.expected_income
    end
  end

  teardown { page.driver.browser.manage.window.resize_to(1400, 1400) }
end
