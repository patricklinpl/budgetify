require "application_system_test_case"

class ReflectNetWorthNegativeBaseSystemTest < ApplicationSystemTestCase
  test "October and November agree across Net Worth summary, chart and table when the starting value is negative" do
    user = users(:one)
    plan = PlanLifecycle.create_plan(user, name: "Net Worth audit")
    savings = plan.accounts.create!(name: "Savings", type: "savings", on_budget: true)
    credit = plan.accounts.create!(name: "Credit A", type: "creditCard", on_budget: true)
    loan = plan.accounts.create!(name: "Loan", type: "personalLoan", on_budget: false)
    writer = TransactionWriter.new(plan)
    record = lambda do |account, date, amount|
      writer.persist_new!(writer.build("account_id" => account.public_id, "date" => date, "amount" => amount))
    end
    record.call(savings, "2026-10-15", -20_000)
    record.call(savings, "2026-11-20", 45_000)
    record.call(credit, "2026-11-10", -278_210)
    travel_to(Date.new(2026, 11, 15)) { loan.adjust_balance!(-9_750_000) }

    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit users_budget_reflect_net_worth_path(plan.public_id, start: "2026-10", end: "2026-11")

    assert_selector "#nw-total", exact_text: "−$10,003.21"
    assert_selector "#nw-assets", exact_text: "$25.00"
    assert_selector "#nw-debts", exact_text: "−$10,028.21"
    # #64 REPORT-08: the two-month fixture starts below zero and still shows a negative change percent.
    assert_selector "#nw-change.reflect-nw__change--down", text: "−$9,983.21 (-49916.1%)"
    october_dot, november_dot = all("#nw-chart circle.reflect-nw__dot", count: 2)
    assert_operator november_dot["cy"].to_f, :>, october_dot["cy"].to_f
    assert_equal "Net worth chart: 10/26 −$20.00, 11/26 −$10,003.21", find("#nw-chart")["aria-label"]
    within('table[aria-label="Net worth by month"]') do
      assert_selector "tbody tr", count: 2
      assert_selector 'tr[data-month="2026-10"] td[data-label="Net Worth"]', exact_text: "−$20.00"
      within('tr[data-month="2026-11"]') do
        assert_selector 'td[data-label="Net Worth"]', exact_text: "−$10,003.21"
        assert_selector 'td[data-label="Monthly Change"]', exact_text: "−$9,983.21 (-49916.1%)"
      end
    end
  end
end
