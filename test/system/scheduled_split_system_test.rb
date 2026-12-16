require "application_system_test_case"

# #407: a schedule is created, split, entered and the entry undone in the browser.
class ScheduledSplitSystemTest < ApplicationSystemTestCase
  test "create, split, enter and undo a split scheduled transaction" do
    user = users(:one)
    plan = PlanLifecycle.create_plan(user, name: "Split schedule plan")
    account = plan.accounts.create!(name: "Checking", type: "checking")
    group = plan.category_groups.create!(name: "Everyday")
    group.categories.create!(budget: plan, name: "Market food")
    group.categories.create!(budget: plan, name: "Beach trip")
    register = users_budget_account_transactions_path(plan.public_id, account.public_id)

    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path

    visit register
    settled_click_link "Add Scheduled"
    fill_in "Payee", with: "Market"
    select "Monthly", from: "Repeats"
    find_field("Outflow").send_keys("30")
    settled_click_button "Save", exact: true
    assert_text "Scheduled transaction saved."
    scheduled = plan.scheduled_transactions.sole

    within("tr.data-table__row--scheduled") { settled_click_link "Edit" }
    settled_click_link "Split this scheduled transaction"
    assert_text "Split scheduled transaction"
    { 0 => [ "Market food", "20" ], 1 => [ "Beach trip", "10" ] }.each do |index, (category, amount)|
      select category, from: "split_rows_#{index}_category_id"
      find("#split_rows_#{index}_outflow").send_keys(amount)
    end
    settled_click_button "Save split"
    assert_text "Split saved."
    assert_selector "tr.data-table__row--scheduled td[data-label=Category]", text: "Split"
    assert_equal [ -20_000, -10_000 ], scheduled.reload.lines.map(&:amount)

    within("tr.data-table__row--scheduled") { settled_click_button "Enter Now" }
    assert_text "Entered the scheduled transaction."
    posted = plan.transactions.not_deleted.sole
    assert_equal [ -30_000, [ -20_000, -10_000 ] ], [ posted.amount, posted.sub_transactions.order(:id).map(&:amount) ]
    assert_equal(-30_000, account.reload.balance)

    settled_click_button "Undo"
    assert_text "Undid entering the scheduled transaction."
    assert_empty plan.transactions.not_deleted
    assert_equal 0, account.reload.balance
    assert_equal 2, scheduled.reload.lines.count
  end
end
