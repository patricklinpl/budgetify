require "application_system_test_case"

# #61 UI slice 1 in a real browser: add a scheduled transaction from the
# register toolbar, see it listed above the posted rows, edit it, delete it
# and Undo the delete. No balance ever changes (SCHED-01, SCHED-02).
class ScheduledTransactionsSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Scheduled plan")
    @account = @plan.accounts.create!(name: "Checking", type: "checking")
    group = @plan.category_groups.create!(name: "Everyday")
    @category = group.categories.create!(budget: @plan, name: "Rent")
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  def register_path = users_budget_account_transactions_path(@plan.public_id, @account.public_id)

  test "add, list, edit, delete and undo a scheduled transaction" do
    visit register_path
    settled_click_link "Add Scheduled"
    assert_text "Add scheduled transaction"
    fill_in "Payee", with: "Landlord"
    select "Rent", from: "Category"
    select "Twice a month", from: "Repeats"
    find_field("Outflow").send_keys("10")
    settled_click_button "Save", exact: true
    with_input_diagnostics("Save") do
      assert_text "Scheduled transaction saved."
      assert_selector "tr.data-table__row--scheduled td[data-label=Payee]", text: "Landlord"
      assert_selector "tr.data-table__row--scheduled td[data-label=Status]", text: /Scheduled/
      assert_selector "tr.data-table__row--scheduled td[data-label=Outflow]", text: "$10.00"
      assert_text "scheduled, Twice a month"
    end
    assert_equal 0, @account.reload.balance
    assert_equal 0, @account.transactions.count
    scheduled = @plan.scheduled_transactions.last
    assert_equal Date.current.tomorrow, scheduled.date_next

    within("tr.data-table__row--scheduled") { settled_click_link "Edit" }
    assert_text "Edit scheduled transaction"
    assert_equal "10.00", find_field("Outflow").value
    find_field("Outflow").send_keys([ :control, "a" ], "12")
    settled_click_button "Save", exact: true
    with_input_diagnostics("Save") do
      assert_text "Scheduled transaction saved."
      assert_selector "tr.data-table__row--scheduled td[data-label=Outflow]", text: "$12.00"
    end
    assert_equal 0, @account.reload.balance

    within("tr.data-table__row--scheduled") { settled_click_link "Edit" }
    settled_click_button "Delete scheduled transaction"
    assert_text "Scheduled transaction deleted."
    assert_no_selector "tr.data-table__row--scheduled"
    assert scheduled.reload.deleted
    assert_equal 0, @account.reload.balance

    settled_click_button "Undo"
    with_input_diagnostics("Undo") do
      assert_text "Undid deleting the scheduled transaction."
      assert_selector "tr.data-table__row--scheduled", count: 1
    end
    assert_not scheduled.reload.deleted
    assert_equal 0, @account.reload.balance
  end

  test "enter now posts the occurrence and advances the schedule" do
    visit register_path
    settled_click_link "Add Scheduled"
    fill_in "Payee", with: "Landlord"
    select "Rent", from: "Category"
    select "Twice a month", from: "Repeats"
    find_field("Outflow").send_keys("10")
    settled_click_button "Save", exact: true
    assert_text "Scheduled transaction saved."

    within("tr.data-table__row--scheduled") { settled_click_button "Enter Now" }
    with_input_diagnostics("Enter Now") do
      assert_text "Entered the scheduled transaction."
      assert_selector "tr.data-table__row:not(.data-table__row--scheduled) td[data-label=Date] time[datetime='#{Date.current.iso8601}']"
      assert_selector "tr.data-table__row:not(.data-table__row--scheduled) td[data-label=Outflow]", text: "$10.00"
    end
    assert_equal 1, @account.transactions.count
    assert_equal(-10_000, @account.reload.balance)
    scheduled = @plan.scheduled_transactions.last
    assert_equal ScheduledTransaction.next_twice_a_month(Date.current.tomorrow), scheduled.reload.date_next
  end

  # #61 reference T vectors (2026-11-23): a Never schedule posts once and
  # leaves the list; a transfer schedule posts the pair and advances.
  test "enter now on a never schedule and on a transfer schedule" do
    savings = @plan.accounts.create!(name: "Savings", type: "savings")
    payee = @plan.payees.create!(name: "TEST Recurrence")
    date = Date.current.advance(days: 6)
    never = @plan.scheduled_transactions.create!(account: @account, date_first: date, date_next: date, frequency: "never",
      amount: -10_000, payee: payee, category: @category)
    transfer = @plan.scheduled_transactions.create!(account: @account, date_first: date, date_next: date, frequency: "twiceAMonth",
      amount: -10_000, payee: savings.transfer_payee, transfer_account: savings)

    visit register_path
    assert_selector "tr.data-table__row--scheduled", count: 2
    within("tr.data-table__row--scheduled", text: "TEST Recurrence") { settled_click_button "Enter Now" }
    with_input_diagnostics("Enter Now (never)") do
      assert_text "Entered the scheduled transaction."
      assert_selector "tr.data-table__row--scheduled", count: 1
      assert_selector "tr.data-table__row:not(.data-table__row--scheduled) td[data-label=Payee]", text: "TEST Recurrence"
    end
    assert never.reload.deleted
    assert_equal(-10_000, @account.reload.balance)

    within("tr.data-table__row--scheduled", text: "Savings") { settled_click_button "Enter Now" }
    with_input_diagnostics("Enter Now (transfer)") do
      assert_text "Entered the scheduled transaction."
      assert_selector "tr.data-table__row--scheduled td[data-label=Date] time[datetime='#{ScheduledTransaction.next_twice_a_month(date).iso8601}']"
    end
    assert_equal ScheduledTransaction.next_twice_a_month(date), transfer.reload.date_next
    assert_equal(-20_000, @account.reload.balance)
    assert_equal 10_000, savings.reload.balance

    settled_click_button "Undo"
    with_input_diagnostics("Undo") do
      assert_text "Undid entering the scheduled transaction."
      assert_selector "tr.data-table__row--scheduled td[data-label=Date] time[datetime='#{date.iso8601}']"
    end
    assert_equal date, transfer.reload.date_next
    assert_equal 0, savings.reload.balance
    assert_equal(-10_000, @account.reload.balance)
  end
end
