require "application_system_test_case"

class DatedBalanceTargetSystemTest < ApplicationSystemTestCase
  test "TARGET-MODE-01 switching dated Balance to Fill and undoing preserves the ledger" do
    travel_to Date.new(2026, 11, 14)
    user = users(:one)
    plan = PlanLifecycle.create_plan(user, name: "Target modes")
    savings = Account.open!(budget: plan, attributes: { "name" => "Savings", "type" => "savings", "balance" => 45_000 })
    Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 955_000 })
    category = plan.category_groups.create!(name: "Everyday").categories.create!(budget: plan, name: "Trip")
    month = Date.current.beginning_of_month
    MonthAssignment.set!(budget: plan, category: category, month: month, amount: 56_790, user: user)
    writer = TransactionWriter.new(plan)
    spend = writer.build("account_id" => savings.public_id, "date" => Date.current.iso8601,
      "amount" => -10_000, "payee_name" => "Store", "category_id" => category.public_id, "cleared" => "cleared")
    writer.persist_new!(spend)
    ledger = -> {
      [ plan.money_movements.order(:id).ids, plan.transactions.order(:id).pluck(:id, :amount),
        savings.reload.balance, category.month_categories.pluck(:month, :budgeted, :activity) ]
    }
    before = ledger.call

    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit target_users_budget_category_path(plan.public_id, category.public_id)
    assert_selector "[data-field-ready=true]"
    choose "Custom"
    choose "Have a balance of"
    check "Custom: have a balance by a due date"
    due = Date.new(2026, 12, 31)
    find_field("Custom: due date").set(due)
    find("#target_amount").send_keys("200", :enter)
    balance = "current $46.79, to go $153.21. 23% complete. Assign $48.21 this month to stay on track."
    assert_text balance
    assert_equal before, ledger.call

    choose "Fill up to"
    find_field("Custom: due date").set(due)
    find("#target_amount").send_keys([ :control, "a" ], "200", :enter)
    assert_text "funded $56.79, to go $143.21. 28% funded. Assign $43.21 more this month."
    assert_equal before, ledger.call
    click_button "Undo"
    assert_text balance
    page.refresh
    assert_field "Have a balance of", checked: true
    assert_equal due.iso8601, find_field("Custom: due date").value
    assert_text balance
    assert_equal before, ledger.call
    writer.destroy!(spend)
    assert_equal 45_000, savings.reload.balance
  end
end
