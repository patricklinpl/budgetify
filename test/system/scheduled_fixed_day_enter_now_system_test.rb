require "application_system_test_case"

# #61 SCHED-03 [reference]: scheduled/enter_now/{daily,weekly2,
# every_other_week,every_4_weeks}.json. Frequency names come from the
# captured payloads. The last three captures include an edit; these tests
# start at the named frequency and verify the observed Enter Now outcome.
class ScheduledFixedDayEnterNowSystemTest < ApplicationSystemTestCase
  TODAY = Date.new(2026, 12, 14)
  STARTING_MILLIUNITS = 1_010_000
  OUTFLOW_MILLIUNITS = -10_000
  SCHEDULED = "tr.data-table__row--scheduled".freeze
  POSTED = "tr.data-table__row:not(.data-table__row--scheduled)".freeze

  {
    "daily" => %w[2026-12-20 2026-12-21],
    "weekly" => %w[2026-12-21 2026-12-28],
    "everyOtherWeek" => %w[2026-12-28 2027-01-11],
    "every4Weeks" => %w[2027-01-26 2027-02-23]
  }.each do |frequency, (first_date, next_date)|
    test "#{frequency} Enter Now posts once today and advances the same schedule" do
      travel_to(Time.zone.local(TODAY.year, TODAY.month, TODAY.day, 12)) do
        setup_register
        settled_click_link "Add Scheduled"
        fill_in "Date", with: Date.iso8601(first_date)
        fill_in "Payee", with: "Fixture Store"
        select "Vacation", from: "Category"
        find("#scheduled_transaction_frequency option[value='#{frequency}']").select_option
        find_field("Outflow").send_keys("10")
        settled_click_button "Save", exact: true
        assert_text "Scheduled transaction saved."
        @schedule = @plan.scheduled_transactions.not_deleted.sole
        assert_schedule(frequency, first_date, first_date)
        assert_empty posted_expenses
        assert_no_selector "#{POSTED} td[data-label=Payee]", exact_text: "Fixture Store"
        assert_balances(0)
        proof("#{frequency}-before")

        within(SCHEDULED) { settled_click_button "Enter Now" }
        assert_text "Entered the scheduled transaction."
        assert_entered(frequency, first_date, next_date)
        proof("#{frequency}-entered")

        # Reload is a Budgetify persistence check, not a reference claim.
        posted_id = posted_expenses.sole.id
        visit @register
        assert_entered(frequency, first_date, next_date)
        assert_equal posted_id, posted_expenses.sole.id
        proof("#{frequency}-reloaded")
      end
    end
  end

  private
    def setup_register
      user = users(:one)
      @plan = PlanLifecycle.create_plan(user, name: "Fixed-day schedule proof")
      @category = @plan.categories.find_by!(name: "Vacation")
      @account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => STARTING_MILLIUNITS })
      @opening = @account.transactions.find_by!(opening_balance: true).attributes
      @register = users_budget_account_transactions_path(@plan.public_id, @account.public_id)
      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit @register
    end

    def assert_schedule(frequency, first_date, next_date)
      assert_selector SCHEDULED, count: 1
      within(SCHEDULED) do
        assert_selector "time[datetime='#{next_date}']"
        assert_selector "td[data-label=Payee]", exact_text: "Fixture Store"
        assert_selector "td[data-label=Outflow]", exact_text: "$10.00"
      end
      assert_equal [ @schedule.id ], @plan.scheduled_transactions.not_deleted.ids
      assert_equal [ Date.iso8601(first_date), Date.iso8601(next_date), frequency, OUTFLOW_MILLIUNITS, @category.id ],
        @schedule.reload.values_at(:date_first, :date_next, :frequency, :amount, :category_id)
    end

    def assert_entered(frequency, first_date, next_date)
      assert_schedule(frequency, first_date, next_date)
      assert_selector "#{POSTED} td[data-label=Payee]", exact_text: "Fixture Store", count: 1
      within(find(POSTED, text: "Fixture Store")) do
        assert_selector "time[datetime='#{TODAY}']"
        assert_selector "td[data-label=Outflow]", exact_text: "$10.00"
        assert_selector "td[data-label=Status]", exact_text: "Uncleared"
      end
      assert_equal [ TODAY, OUTFLOW_MILLIUNITS, "uncleared", @category.id ], posted_expenses.sole.values_at(:date, :amount, :cleared, :category_id)
      assert_balances(OUTFLOW_MILLIUNITS)
    end

    def posted_expenses = @account.transactions.not_deleted.where(opening_balance: false)

    def assert_balances(uncleared)
      assert_equal @opening, @account.transactions.find_by!(opening_balance: true).attributes
      assert_equal [ STARTING_MILLIUNITS, uncleared, STARTING_MILLIUNITS + uncleared ],
        @account.reload.values_at(:cleared_balance, :uncleared_balance, :balance)
      within(".shell-balance-summary") do
        assert_text "Cleared $1,010.00"
        assert_text(uncleared.zero? ? "Uncleared $0.00" : "Uncleared -$10.00")
        assert_text(uncleared.zero? ? "Working $1,010.00" : "Working $1,000.00")
      end
    end

    def proof(name)
      return unless ENV["SCHEDULE_FIXED_DAY_PROOF"]

      save_screenshot(File.join(ENV.fetch("SCHEDULE_FIXED_DAY_PROOF"), "#{name}.png"))
    end
end
