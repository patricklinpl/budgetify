require "application_system_test_case"

class ReflectSpendingGroupsSystemTest < ApplicationSystemTestCase
  # #64 REPORT-09 [reference T]: with the temporary October purchase deleted,
  # switching Spending Breakdown from Categories to Groups preserves the total
  # and shows the loan paired category under its group; switching back and
  # resetting to This month restores every earlier amount.
  test "switching to Groups keeps the totals and groups the paired loan payment" do
    travel_to Time.zone.local(2026, 11, 30, 12) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Spending groups audit")
      cash = Account.open!(budget: plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 1_000_000 })
      savings = Account.open!(budget: plan, attributes: { "name" => "Savings", "type" => "savings", "balance" => 100_000 })
      loan = Account.open!(budget: plan, attributes: { "name" => "Car", "type" => "autoLoan", "balance" => -10_000_000 })
      audit = plan.category_groups.create!(name: "TEST Audit")
      needs = plan.category_groups.create!(name: "Needs")
      loan.update!(paired_category: audit.categories.create!(budget: plan, name: "Loan payment"))
      groceries = needs.categories.create!(budget: plan, name: "Groceries")
      loan.record_loan_payment!(from_account: cash, amount: 300_000, date: Date.current)
      writer = TransactionWriter.new(plan)
      [ 10_000, 10_000, 13_210 ].each_with_index do |amount, index|
        writer.persist_new!(writer.build("account_id" => cash.public_id, "date" => Date.new(2026, 11, 11 + index).iso8601,
          "amount" => -amount, "category_id" => groceries.public_id, "payee_name" => "Grocer"))
      end
      october = writer.persist_new!(writer.build("account_id" => savings.public_id, "date" => "2026-10-15",
        "amount" => -20_000, "category_id" => groceries.public_id, "payee_name" => "Farm stand"))

      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit users_budget_reflect_path(plan.public_id)
      click_link "Last 3 months", exact: true
      assert_text "Range: October 2026 to November 2026. Average over 2 months and 61 days."
      assert_totals("$353.21", "$176.60", "$5.79")
      chosen_range = page.current_url

      visit users_budget_account_transactions_path(plan.public_id, savings.public_id)
      find("input[name='transaction_ids[]'][value='#{october.public_id}']").click
      within(".register-selection-bar") { click_button "Delete", exact: true }
      assert_text "1 transaction deleted."
      assert_predicate october.reload, :deleted?
      after_delete = plan.reload.server_knowledge

      visit chosen_range
      assert_totals("$333.21", "$166.60", "$5.46")

      choose "Groups"
      click_button "Apply", exact: true
      assert_text "Range: October 2026 to November 2026. Average over 2 months and 61 days."
      assert_totals("$333.21", "$166.60", "$5.46")
      assert_selector "table[aria-label='Spending by group']"
      assert_selector "li", exact_text: "TEST Audit: $300.00 (90.0%)"
      assert_selector "li", exact_text: "Needs: $33.21 (10.0%)"
      assert_group_row("TEST Audit", "$300.00", "90.0%", 1)
      assert_group_row("Needs", "$33.21", "10.0%", 3)

      choose "Categories"
      click_button "Apply", exact: true
      assert_selector "table[aria-label='Spending by category']"
      assert_totals("$333.21", "$166.60", "$5.46")
      assert_category_row("Loan payment", "$300.00", 1)
      assert_category_row("Groceries", "$33.21", 3)

      click_link "This month", exact: true
      assert_text "Range: November 2026. Average over 1 month and 30 days."
      assert_totals("$333.21", "$333.21", "$11.11")
      assert_category_row("Loan payment", "$300.00", 1)
      assert_category_row("Groceries", "$33.21", 3)
      assert_equal after_delete, plan.reload.server_knowledge
    end
  end

  private
    def assert_totals(total, monthly, daily)
      assert_selector "#reflect-total", exact_text: total
      assert_selector "#reflect-monthly", exact_text: monthly
      assert_selector "#reflect-daily", exact_text: daily
    end

    def assert_group_row(name, amount, share, count)
      within("table[aria-label='Spending by group'] tbody tr", text: name) do
        assert_selector "td[data-label=Amount]", exact_text: amount
        assert_selector "td[data-label=Share]", exact_text: share
        assert_selector "td[data-label=Transactions]", exact_text: count.to_s
      end
    end

    def assert_category_row(name, amount, count)
      within("table[aria-label='Spending by category'] tbody tr", text: name) do
        assert_selector "td[data-label=Amount]", exact_text: amount
        assert_selector "td[data-label=Transactions]", exact_text: count.to_s
      end
    end
end
