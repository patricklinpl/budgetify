require "application_system_test_case"

class ReflectNetWorthAccountScopeSystemTest < ApplicationSystemTestCase
  test "excluding a tracking account also excludes its prior balance from the first monthly change" do
    travel_to Time.zone.local(2026, 11, 23, 12) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Net Worth accounts")
      cash = plan.accounts.create!(name: "Cash", type: "checking", on_budget: true)
      card_a = plan.accounts.create!(name: "Card A", type: "creditCard", on_budget: true)
      card_b = plan.accounts.create!(name: "Card B", type: "creditCard", on_budget: true)
      tracking = plan.accounts.create!(name: "Tracking liability", type: "otherLiability", on_budget: false)
      writer = TransactionWriter.new(plan)
      [ [ cash, "2026-10-15", 1_000_000 ], [ tracking, "2026-10-15", -12_340 ],
        [ cash, "2026-11-10", -65_000 ], [ card_a, "2026-11-10", -100_000 ], [ card_b, "2026-11-10", -100_000 ] ].each do |account, date, amount|
        writer.persist_new!(writer.build("account_id" => account.public_id, "date" => date, "amount" => amount))
      end
      knowledge = plan.reload.server_knowledge

      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit users_budget_reflect_net_worth_path(plan.public_id, range: "this_month")
      assert_totals("$722.66", "−$212.34")
      assert_equal "Net worth chart: 11/26 $722.66", find("#nw-chart")["aria-label"]
      assert_selector 'tr[data-month="2026-11"] td[data-label="Monthly Change"]', text: "−$265.00"
      within("#net-worth-accounts") do
        find("summary", exact_text: "All Accounts").click
        click_button "Select All", exact: true
        uncheck "Tracking liability"
        click_button "Done", exact: true
      end

      assert_totals("$735.00", "−$200.00")
      assert_equal "Net worth chart: 11/26 $735.00", find("#nw-chart")["aria-label"]
      within('tr[data-month="2026-11"]') do
        assert_selector 'td[data-label="Net Worth"]', exact_text: "$735.00"
        assert_selector 'td[data-label="Monthly Change"]', exact_text: "−$265.00 (-26.5%)"
      end
      click_link "Reset", exact: true
      assert_totals("$722.66", "−$212.34")
      assert_selector "#net-worth-accounts summary", exact_text: "All Accounts"
      assert_selector 'tr[data-month="2026-11"] td[data-label="Net Worth"]', exact_text: "$722.66"
      assert_equal knowledge, plan.reload.server_knowledge
    end
  end

  private
    def assert_totals(net, debts)
      assert_selector "#nw-total", exact_text: net
      assert_selector "#nw-assets", exact_text: "$935.00"
      assert_selector "#nw-debts", exact_text: debts
    end
end
