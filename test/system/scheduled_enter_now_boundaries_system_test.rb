require "application_system_test_case"

# #61 SCHED-03 [reference]: fixtures/undocumented/scheduled/enter_now/
# monthly_30_first.json, monthly_31_{first,second,third}.json, yearly_29_feb_{first,second}.json,
# and twice_a_month_31_{first,second}.json. Only those advances were captured.
class ScheduledEnterNowBoundariesSystemTest < ApplicationSystemTestCase
  CAPTURE_DAY = Date.new(2026, 12, 15)
  POSTED = "tr.data-table__row:not(.data-table__row--scheduled)".freeze
  SCHEDULED = "tr.data-table__row--scheduled".freeze

  test "monthly Enter Now clamps a January 30 schedule in February" do
    replay_boundary("Monthly", "monthly", %w[2027-01-30 2027-02-28], "monthly-30")
  end

  test "monthly Enter Now returns to day 31 after February and clamps in April" do
    replay_boundary("Monthly", "monthly", %w[2027-01-31 2027-02-28 2027-03-31 2027-04-30], "monthly")
  end

  test "yearly Enter Now clamps a leap-day schedule on the next two non-leap years" do
    replay_boundary("Yearly", "yearly", %w[2028-02-29 2029-02-28 2030-02-28], "yearly")
  end

  test "twice-monthly Enter Now preserves the January 31 anchor through both February advances" do
    replay_boundary("Twice a month", "twiceAMonth", %w[2027-01-31 2027-02-16 2027-02-28], "twice-monthly")
  end

  # #61 [reference]: fixtures/undocumented/scheduled/edit/amount_and_date.json.
  test "edit the April 30 monthly schedule to May 15 and change the outflow in one save" do
    travel_to(Time.zone.local(CAPTURE_DAY.year, CAPTURE_DAY.month, CAPTURE_DAY.day, 12)) do
      setup_register
      create_schedule(Date.new(2027, 1, 31), "Monthly")
      %w[2027-02-28 2027-03-31 2027-04-30].each_with_index do |date, index|
        within(SCHEDULED) { settled_click_button "Enter Now" }
        assert_text "Entered the scheduled transaction."
        assert_register(date, index + 1)
      end
      posted_rows = all(POSTED, count: 3).map(&:text)
      posted_records = @account.transactions.not_deleted.order(:id).map(&:attributes)
      proof("combined-edit-before")

      within(SCHEDULED) { settled_click_link "Edit" }
      assert_text "Edit scheduled transaction"
      assert_equal "2027-04-30", find_field("Date").value
      assert_equal "10.00", find_field("Outflow").value
      fill_in "Date", with: Date.new(2027, 5, 15)
      find_field("Date").send_keys(:tab)
      find_field("Outflow").send_keys([ :control, "a" ], "25")
      proof("combined-edit-editor")
      settled_click_button "Save", exact: true
      assert_text "Scheduled transaction saved."
      assert_combined_edit(posted_rows, posted_records)
      proof("combined-edit-after")

      # Budgetify controls. The reference did not re-read the row after reload
      # or verify the Repeat control after saving.
      visit @register
      assert_combined_edit(posted_rows, posted_records)
      proof("combined-edit-reload")
    end
  end

  # #61 [reference]: fixtures/undocumented/scheduled/enter_now/opt9.json through
  # opt14.json. Explicit frequency enums come from the requests, not a readback
  # of the YNAB menu labels. The browser observations follow Save + Enter Now.
  test "edit and enter the same schedule through the captured longer repeat chain" do
    posting_day = Date.new(2026, 12, 14)
    travel_to(Time.zone.local(2026, 12, 14, 12)) do
      setup_register
      date = "2027-03-23"
      create_schedule(Date.iso8601(date), "Monthly")
      assert_register(date, 0, posting_day: posting_day)
      proof("long-repeat-starting")

      [
        [ "Every other month", "everyOtherMonth", "2027-05-23" ],
        [ "Every 3 months", "every3Months", "2027-08-23" ],
        [ "Every 4 months", "every4Months", "2027-12-23" ],
        [ "Twice a year", "twiceAYear", "2028-06-23" ],
        [ "Yearly", "yearly", "2029-06-23" ],
        [ "Every other year", "everyOtherYear", "2031-06-23" ]
      ].each_with_index do |(label, frequency, next_date), index|
        within(SCHEDULED) { settled_click_link "Edit" }
        assert_equal date, find_field("Date").value
        select label, from: "Repeats"
        settled_click_button "Save", exact: true
        assert_text "Scheduled transaction saved."
        # Budgetify check between the two actions; no equivalent reference
        # browser readback was captured at this point.
        assert_register(date, index, posting_day: posting_day)
        assert_equal frequency, @schedule.reload.frequency
        proof("long-repeat-before-last-entry") if frequency == "everyOtherYear"

        within(SCHEDULED) { settled_click_button "Enter Now" }
        assert_text "Entered the scheduled transaction."
        assert_register(next_date, index + 1, posting_day: posting_day)
        assert_equal frequency, @schedule.reload.frequency
        date = next_date
      end
      proof("long-repeat-after-last-entry")

      # Reload is a Budgetify-only control.
      visit @register
      assert_register("2031-06-23", 6, posting_day: posting_day)
      assert_equal "everyOtherYear", @schedule.reload.frequency
      proof("long-repeat-reload")
    end
  end

  # #61 [reference]: twice_a_month.json and monthly.json record the results
  # after Save + Enter Now. Recreate only each vector's incoming saved state.
  [
    [ "Every other week", "Twice a month", "twiceAMonth", "2027-01-11", "2027-01-26", "jan-twice-monthly" ],
    [ "Every 4 weeks", "Monthly", "monthly", "2027-02-23", "2027-03-23", "feb-monthly" ]
  ].each do |previous_label, label, frequency, before_date, after_date, proof_name|
    test "edit repeat to #{label} and enter the captured short-chain occurrence" do
      posting_day = Date.new(2026, 12, 14)
      travel_to(Time.zone.local(2026, 12, 14, 12)) do
        setup_register
        create_schedule(Date.iso8601(before_date), previous_label)
        assert_register(before_date, 0, posting_day: posting_day)
        proof("#{proof_name}-before")

        within(SCHEDULED) { settled_click_link "Edit" }
        assert_equal before_date, find_field("Date").value
        select label, from: "Repeats"
        settled_click_button "Save", exact: true
        assert_text "Scheduled transaction saved."
        # Budgetify check between actions. The reference did not read back
        # the browser row at this point or reload after Enter Now.
        assert_register(before_date, 0, posting_day: posting_day)
        assert_equal frequency, @schedule.reload.frequency

        within(SCHEDULED) { settled_click_button "Enter Now" }
        assert_text "Entered the scheduled transaction."
        assert_register(after_date, 1, posting_day: posting_day)
        assert_equal frequency, @schedule.reload.frequency
        proof("#{proof_name}-after")

        posted_id = @account.transactions.not_deleted.sole.id
        visit @register
        assert_register(after_date, 1, posting_day: posting_day)
        assert_equal frequency, @schedule.reload.frequency
        assert_equal posted_id, @account.transactions.not_deleted.sole.id
      end
    end
  end

  # #61 D-1 [engineering]: editing only the frequency while the date shown is a
  # clamped occurrence keeps the schedule's own day (date_first), so month ends
  # survive; a date the user changes re-anchors. A full page load starts a new
  # Undo history, so the reload and the Undo/Redo chain are separate tests.
  FREQUENCY_ANCHOR_VECTORS = [
    [ "Monthly", "monthly", "Every other month", "everyOtherMonth", "2027-01-31", "2027-02-28", "2027-03-31" ],
    [ "Twice a month", "twiceAMonth", "Monthly", "monthly", "2027-01-31", "2027-02-16", "2027-02-28" ]
  ].freeze

  FREQUENCY_ANCHOR_VECTORS.each do |start_label, start_frequency, label, frequency, first, shown, following|
    test "edit only the repeat from #{start_label} to #{label} on #{shown}, reload, and enter: next is #{following}" do
      travel_to(Time.zone.local(CAPTURE_DAY.year, CAPTURE_DAY.month, CAPTURE_DAY.day, 12)) do
        setup_register
        create_schedule(Date.iso8601(first), start_label)
        within(SCHEDULED) { settled_click_button "Enter Now" }
        assert_text "Entered the scheduled transaction."
        assert_register(shown, 1)
        proof("freq-anchor-#{frequency}-before")

        within(SCHEDULED) { settled_click_link "Edit" }
        assert_equal shown, find_field("Date").value
        select label, from: "Repeats"
        settled_click_button "Save", exact: true
        assert_text "Scheduled transaction saved."
        assert_register(shown, 1)
        assert_equal [ Date.iso8601(first), frequency ], @schedule.reload.values_at(:date_first, :frequency)
        visit @register
        assert_register(shown, 1)
        proof("freq-anchor-#{frequency}-saved")

        within(SCHEDULED) { settled_click_button "Enter Now" }
        assert_text "Entered the scheduled transaction."
        assert_register(following, 2)
        proof("freq-anchor-#{frequency}-after")
        visit @register
        assert_register(following, 2)
        assert_equal 2, @account.transactions.not_deleted.count
        assert_equal [ Date.iso8601(first), frequency ], @schedule.reload.values_at(:date_first, :frequency)
      end
    end

    test "Undo and Redo of the #{start_label} to #{label} repeat edit restore the anchor with no extra posting" do
      travel_to(Time.zone.local(CAPTURE_DAY.year, CAPTURE_DAY.month, CAPTURE_DAY.day, 12)) do
        setup_register
        create_schedule(Date.iso8601(first), start_label)
        within(SCHEDULED) { settled_click_button "Enter Now" }
        assert_text "Entered the scheduled transaction."
        within(SCHEDULED) { settled_click_link "Edit" }
        select label, from: "Repeats"
        settled_click_button "Save", exact: true
        assert_text "Scheduled transaction saved."
        within(SCHEDULED) { settled_click_button "Enter Now" }
        assert_text "Entered the scheduled transaction."
        assert_register(following, 2)

        settled_click_button "Undo", exact: true
        assert_text "Undid entering the scheduled transaction."
        assert_register(shown, 1)
        settled_click_button "Undo", exact: true
        assert_text "Undid the scheduled transaction edit."
        assert_register(shown, 1)
        assert_equal [ Date.iso8601(first), start_frequency ], @schedule.reload.values_at(:date_first, :frequency)
        settled_click_button "Redo", exact: true
        assert_text "Redid the scheduled transaction edit."
        assert_register(shown, 1)
        assert_equal [ Date.iso8601(first), frequency ], @schedule.reload.values_at(:date_first, :frequency)
        settled_click_button "Redo", exact: true
        assert_text "Redid entering the scheduled transaction."
        assert_register(following, 2)
        assert_equal 2, @account.transactions.not_deleted.count
      end
    end
  end

  private
    def replay_boundary(repeats, frequency, dates, proof_name)
      travel_to(Time.zone.local(CAPTURE_DAY.year, CAPTURE_DAY.month, CAPTURE_DAY.day, 12)) do
        setup_register
        first = Date.iso8601(dates.first)
        create_schedule(first, repeats)
        assert_register(dates.first, 0)
        proof("#{proof_name}-starting")

        dates.drop(1).each_with_index do |next_date, index|
          within(SCHEDULED) { settled_click_button "Enter Now" }
          assert_text "Entered the scheduled transaction."
          assert_register(next_date, index + 1)
          assert_equal [ first, frequency, -10_000 ], @schedule.reload.values_at(:date_first, :frequency, :amount)
          proof("#{proof_name}-advance-#{index + 1}")
        end

        # Budgetify control: one Undo/Redo for the final manual occurrence.
        settled_click_button "Undo", exact: true
        assert_text "Undid entering the scheduled transaction."
        assert_register(dates[-2], dates.size - 2)
        settled_click_button "Redo", exact: true
        assert_text "Redid entering the scheduled transaction."
        assert_register(dates.last, dates.size - 1)
        visit @register
        assert_register(dates.last, dates.size - 1)
        proof("#{proof_name}-reload")
      end
    end

    def create_schedule(date, repeats)
      settled_click_link "Add Scheduled"
      fill_in "Date", with: date
      fill_in "Payee", with: "Fixture Store"
      select "Fixture Rent", from: "Category"
      select repeats, from: "Repeats"
      find_field("Outflow").send_keys("10")
      settled_click_button "Save", exact: true
      assert_text "Scheduled transaction saved."
      @schedule = @plan.scheduled_transactions.not_deleted.sole
    end

    def assert_combined_edit(posted_rows, posted_records)
      assert_selector SCHEDULED, count: 1
      within(SCHEDULED) do
        assert_selector "time[datetime='2027-05-15']"
        assert_selector "td[data-label=Payee]", exact_text: "Fixture Store"
        assert_selector "td[data-label=Outflow]", exact_text: "$25.00"
      end
      assert_equal posted_rows, all(POSTED, count: 3).map(&:text)
      assert_equal posted_records, @account.transactions.not_deleted.order(:id).map(&:attributes)
      assert_equal [ @schedule.id ], @plan.scheduled_transactions.not_deleted.ids
      assert_equal [ Date.new(2027, 5, 15), "monthly", -25_000 ], @schedule.reload.values_at(:date_next, :frequency, :amount)
      assert_equal [ 0, -30_000, -30_000 ], @account.reload.values_at(:cleared_balance, :uncleared_balance, :balance)
    end

    def setup_register
      user = users(:one)
      @plan = PlanLifecycle.create_plan(user, name: "Schedule boundary proof")
      @account = @plan.accounts.create!(name: "Checking", type: "checking")
      group = @plan.category_groups.create!(name: "Everyday")
      group.categories.create!(budget: @plan, name: "Fixture Rent")
      @register = users_budget_account_transactions_path(@plan.public_id, @account.public_id)
      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit @register
    end

    def assert_register(next_date, entered, posting_day: CAPTURE_DAY)
      assert_selector SCHEDULED, count: 1
      within(SCHEDULED) do
        assert_selector "time[datetime='#{next_date}']"
        assert_selector "td[data-label=Payee]", exact_text: "Fixture Store"
        assert_selector "td[data-label=Outflow]", exact_text: "$10.00"
      end
      assert_selector "#{POSTED} td[data-label=Date] time[datetime='#{posting_day}']", count: entered
      assert_selector "#{POSTED} td[data-label=Outflow]", exact_text: "$10.00", count: entered
      assert_equal [ @schedule.id ], @plan.scheduled_transactions.not_deleted.ids
      assert_equal next_date, @schedule.reload.date_next.iso8601
      assert_equal Array.new(entered, [ posting_day, -10_000 ]), @account.transactions.not_deleted.pluck(:date, :amount)
      assert_equal [ 0, -10_000 * entered, -10_000 * entered ], @account.reload.values_at(:cleared_balance, :uncleared_balance, :balance)
    end

    def proof(name)
      save_screenshot(File.join(ENV.fetch("SCHEDULE_BOUNDARY_PROOF"), "#{name}.png")) if ENV["SCHEDULE_BOUNDARY_PROOF"]
    end
end
