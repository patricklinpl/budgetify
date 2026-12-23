require "application_system_test_case"

class RegisterRecurrenceFlagSystemTest < ApplicationSystemTestCase
  test "a renamed Red flag can be applied just to a posted recurrence" do
    user = users(:one)
    plan = PlanLifecycle.create_plan(user, name: "Recurring flag plan")
    account = Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    payee = plan.payees.create!(name: "Subscription")
    date = Date.current.tomorrow
    scheduled = plan.scheduled_transactions.create!(account: account, payee: payee, date_first: date, date_next: date,
      frequency: "weekly", amount: -12_000)

    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    register = users_budget_account_transactions_path(plan.public_id, account.public_id)
    visit register
    within(scheduled_row) { settled_click_button "Enter Now" }
    assert_text "Entered the scheduled transaction."
    within(posted_row) do
      assert_selector "svg.register-flag--none"
      assert_selector "td[data-label=Outflow]", exact_text: "$12.00"
    end
    assert_equal date + 7, scheduled.reload.date_next
    schedule_after_entry = scheduled.attributes
    posted = account.transactions.not_deleted.where(payee: payee).sole
    assert_equal 88_000, account.reload.balance
    totals_after_entry = find(".shell-balance-summary").text

    open_posted_flag_menu
    click_button "Edit Flags"
    fill_in "Red flag name", with: "Receipt needed"
    click_button "Done"
    assert_text "Flag names saved."
    open_posted_flag_menu
    within("[role=menu][aria-label=Flag]") do
      find("[role=menuitemradio][data-flag-color=red]", text: "Receipt needed").click
    end
    assert_text "1 transaction flagged."
    assert_labeled_posted_row

    visit register
    assert_labeled_posted_row
    within(scheduled_row) do
      assert_selector "svg.register-flag--none"
      assert_selector "td[data-label=Date] time[datetime='#{(date + 7).iso8601}']"
    end
    assert_equal schedule_after_entry, scheduled.reload.attributes
    assert_equal "red", posted.reload.flag_color
    assert_equal(-12_000, posted.amount)
    assert_equal 1, account.transactions.not_deleted.where(payee: payee).count
    assert_equal 88_000, account.reload.balance
    assert_equal totals_after_entry, find(".shell-balance-summary").text
  end

  private
    def scheduled_row = find("tr.data-table__row--scheduled", text: /Subscription/)

    def posted_row = find("tr.data-table__row:not(.data-table__row--scheduled)", text: /Subscription/)

    def open_posted_flag_menu
      within(posted_row) { find("input[data-selection-target=row]").click }
      click_button "Flag"
    end

    def assert_labeled_posted_row
      within(posted_row) do
        assert_selector 'svg.register-flag--red[aria-label="Receipt needed"]'
        assert_selector "td[data-label=Outflow]", exact_text: "$12.00"
      end
    end
end
