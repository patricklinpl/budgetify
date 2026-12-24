require "application_system_test_case"

class ReflectTabReturnSystemTest < ApplicationSystemTestCase
  test "returning to Breakdown after filtering and reloading Trends keeps November" do
    travel_to Date.new(2026, 12, 14) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Reflect tab return probe")
      cash = Account.open!(budget: plan, attributes: { "name" => "AUD Checking", "type" => "checking", "balance" => 1_000_000 })
      group = plan.category_groups.create!(name: "Spending examples")
      vacation = group.categories.create!(budget: plan, name: "Vacation")
      groceries = group.categories.create!(budget: plan, name: "Groceries")
      writer = TransactionWriter.new(plan)
      [ [ vacation, 40, 12 ], [ vacation, 60, 12 ], [ groceries, 25, 12 ], [ groceries, 15, 12 ], [ vacation, 30, 11 ] ].each do |cat, amount, month|
        writer.persist_new!(writer.build("account_id" => cash.public_id, "date" => Date.new(2026, month, 10).iso8601,
          "amount" => -1_000 * amount, "category_id" => cat.public_id))
      end
      cursor = plan.reload.server_knowledge
      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit users_budget_reflect_path(plan.public_id)
      assert_selector "#reflect-total", exact_text: "$140.00"
      find("a[aria-label='Previous range']").click
      assert_selector "nav[aria-label='Spending month']", text: "Nov 2026"
      assert_selector "#reflect-total", exact_text: "$30.00"
      shot "november-first"
      within("nav[aria-label='Reflect reports']") { click_link "Spending Trends" }
      assert_selector "#trends-total", exact_text: "$170.00"
      find(".reflect-range__menu summary").click
      within(".reflect-range__panel") do
        find_field("Custom: start month").send_keys("11", "2026")
        click_button "Apply"
      end
      assert_selector "#trends-range-trigger", exact_text: "Nov 2026 – Dec 2026"
      assert_selector "#trends-average", exact_text: "$85.00"
      find("#trends-categories summary", exact_text: "All Categories").click
      find("#trends-categories input[value='#{groceries.public_id}']").uncheck
      within("#trends-categories") { click_button "Done" }
      assert_selector "#trends-total", exact_text: "$130.00"
      assert_selector "#trends-categories summary", text: /Selected Categories/
      page.refresh
      assert_selector "#trends-total", exact_text: "$130.00"
      assert_selector "#trends-categories summary", text: /Selected Categories/
      shot "trends-after-reload"
      within("nav[aria-label='Reflect reports']") { click_link "Spending Breakdown" }
      assert_selector "h2", exact_text: "Spending Breakdown"
      assert_equal 830_000, cash.reload.balance
      assert_equal cursor, plan.reload.server_knowledge
      shot "breakdown-return"
      assert_selector "nav[aria-label='Spending month']", text: "Nov 2026"
      assert_selector "#reflect-total", exact_text: "$30.00"
      assert_current_path users_budget_reflect_path(plan.public_id, start: "2026-11", end: "2026-11")
      assert_selector "#breakdown-categories-trigger", exact_text: "All Categories"

      click_link "Reset", exact: true
      assert_current_path users_budget_reflect_path(plan.public_id)
      assert_selector "#reflect-total", exact_text: "$140.00"
      within("nav[aria-label='Reflect reports']") { click_link "Spending Trends" }
      within("nav[aria-label='Reflect reports']") { click_link "Spending Breakdown" }
      assert_current_path users_budget_reflect_path(plan.public_id)
      assert_selector "#reflect-total", exact_text: "$140.00"
    end
  end

  private
    def shot(name)
      dir = ENV["PROOF_DIR"]
      return unless dir

      FileUtils.mkdir_p(dir)
      page.save_screenshot(File.join(dir, "#{name}.png"))
    end
end
