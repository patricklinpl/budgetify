require "application_system_test_case"

class OneTimeFillTargetSystemTest < ApplicationSystemTestCase
  test "one-time Fill saves and reopens without repeat controls or allocation actions" do
    travel_to Date.new(2026, 12, 14) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Synthetic Fill proof")
      account = Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 990_000 })
      category = plan.category_groups.create!(name: "Everyday").categories.create!(budget: plan, name: "One-time proof")
      MonthAssignment.set!(budget: plan, category: category, month: Date.current.beginning_of_month, amount: 56_790, user: user)
      writer = TransactionWriter.new(plan)
      writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601,
        "amount" => -10_000, "payee_name" => "Store", "category_id" => category.public_id, "cleared" => "cleared"))
      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      target = target_users_budget_category_path(plan.public_id, category.public_id)
      visit target
      assert_selector "[data-controller~=field][data-field-ready=true]"
      choose "One-time by date"
      assert_no_field "Repeat every (months)"
      assert_button "Create target", disabled: true
      date = find_field("By")
      date.send_keys("12312026", :tab)
      assert_equal "2026-12-31", date.value
      find_field("Fill up to", exact: true).send_keys("200", :enter)
      assert_text "Target saved."
      assert_equal [ "NEED", 0, nil, false, Date.new(2026, 12, 31) ],
        category.reload.values_at(*%w[goal_type goal_cadence goal_cadence_frequency goal_needs_whole_amount goal_target_date])
      2.times do
        visit target
        assert_text "Target: Fill up to $200.00 by Dec 31 2026."
        assert_text "funded $56.79, to go $143.21. 28% funded. Assign $143.21 more this month."
        assert_field "One-time by date", checked: true
        assert_equal "2026-12-31", find_field("By").value
        assert_no_field "Repeat every (months)"
        assert_no_button "Assign remaining"
      end
      click_button id: "plan-menu-trigger"
      within("#plan-menu") { click_button "Hide Amounts" }
      within("#hide-amounts-dialog") { click_button "Continue" }
      assert_text "funded •••••, to go •••••. 28% funded. Assign ••••• more this month."
      assert_no_text(/\$200\.00|\$56\.79|\$143\.21/)
      assert_equal "2026-12-31", find_field("By").value
      visit users_budget_path(plan.public_id)
      click_button id: "plan-menu-trigger"
      within("#plan-menu") { click_button "Unhide Amounts" }
      within(find("[data-testid='assigned-editor-#{category.public_id}']").ancestor("tr")) do
        assert_selector "td[data-label=Available]", text: "$46.79"
      end
    end
  ensure
    page.execute_script("window.localStorage.removeItem('budgetify.hideAmounts')")
  end
end
