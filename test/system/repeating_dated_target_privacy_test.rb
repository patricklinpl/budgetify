require "application_system_test_case"

class RepeatingDatedTargetPrivacyTest < ApplicationSystemTestCase
  test "dated target masks both surfaces and fits at phone width" do
    travel_to Date.new(2026, 11, 23) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Synthetic dated privacy")
      group = plan.category_groups.create!(name: "Everyday")
      category = group.categories.create!(budget: plan, name: "Dated privacy proof")
      MonthAssignment.set!(budget: plan, category: category, month: Date.current.beginning_of_month, amount: 56_790, user: user)
      MonthlyTarget.set_repeating_dated!(category, 200_000, date: Date.new(2026, 12, 31), month: Date.current.beginning_of_month, repeat_interval: 2)
      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      editor = target_users_budget_category_path(plan.public_id, category.public_id)
      preview = users_budget_path(plan.public_id, month: "2026-12")
      row = "[data-snapshot-category='#{category.public_id}']"
      visit editor
      assert_text "funded $56.79, to go $143.21"
      click_button id: "plan-menu-trigger"
      within("#plan-menu") { click_button "Hide Amounts" }
      within("#hide-amounts-dialog") { click_button "Continue" }
      assert_selector "html[data-amounts-masked]", visible: :all
      assert_text "funded •••••, to go •••••"
      assert_text "Assign ••••• more this month"
      assert_no_text(/\$200\.00|\$56\.79|\$143\.21|\$43\.21/)
      assert_equal "2026-12-31", find_field("Custom: due date").value
      assert_field "Repeat every (months)", with: "2"
      page.driver.browser.manage.window.resize_to(390, 844)
      # The phone media query collapses the sidebar asynchronously after resize.
      assert_selector ".app-shell.app-shell--collapsed"
      containment = page.evaluate_script(<<~JS)
        (() => {
          const controls = [...document.querySelectorAll('#target_custom_date, #target_repeat_interval')].map(control => {
            const { left, right, width } = control.getBoundingClientRect();
            return { id: control.id, left, right, width };
          });
          const viewportWidth = innerWidth;
          const documentWidth = document.documentElement.scrollWidth;
          return (controls.every(control => control.right <= viewportWidth) && documentWidth <= viewportWidth)
            || { viewportWidth, documentWidth, controls };
        })()
      JS
      assert_equal true, containment, "Expected both dated target controls and document to fit the viewport"
      page.driver.browser.manage.window.resize_to(1400, 1257)
      visit preview
      assert_selector "html[data-amounts-masked]", visible: :all
      within(row) do
        assert_text "••••• needed by Dec 31 2026"
        assert_selector "[data-label=Available]", text: "•••••"
        assert_no_text(/\$143\.21|\$56\.79/)
      end
      plan.update!(currency_format: CurrencyFormat.default.storage_json.merge("iso_code" => "JPY", "decimal_digits" => 0, "currency_symbol" => "¥", "display_symbol" => false))
      visit editor
      assert_selector "html[data-amounts-masked]", visible: :all
      assert_no_text(/\b200\b|\b143\b|\b56\.790\b|\b43\.210\b/)
      visit preview
      assert_selector "html[data-amounts-masked]", visible: :all
      assert_selector "#{row} .budget-grid__need-text", text: /••••• needed by Dec 31 2026/
      assert_no_text(/\b143(?:\.210)?\b/)
    end
  ensure
    page.execute_script("window.localStorage.removeItem('budgetify.hideAmounts')")
  end
end
