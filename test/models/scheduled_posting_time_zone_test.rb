require "test_helper"

class ScheduledPostingTimeZoneTest < ActiveSupport::TestCase
  test "one hourly run separates tomorrow in Kiritimati from today in Vancouver" do
    date = Date.new(2027, 1, 1)
    east = schedule(users(:one), "Pacific/Kiritimati", date)
    west = schedule(users(:two), "America/Vancouver", date)
    travel_to Time.utc(2026, 12, 31, 10) do
      PostDueSchedulesJob.perform_now
      assert_equal [ date ], posted_dates(east)
      assert_empty posted_dates(west)
      assert_equal "UTC", Time.zone.name
    end
    travel_to Time.utc(2027, 1, 1, 2) do
      PostDueSchedulesJob.perform_now
      assert_empty posted_dates(west)
      assert_equal date, west.reload.date_next
      assert_equal [ date ], posted_dates(east)
    end
  end

  test "a missing zone stays on UTC even if a worker has another zone" do
    date = Date.new(2027, 1, 1)
    item = schedule(users(:one), nil, date)
    Time.use_zone("Asia/Tokyo") do
      travel_to Time.utc(2026, 12, 31, 23, 59) do
        PostDueSchedulesJob.perform_now
        assert_empty posted_dates(item)
        assert_equal "Asia/Tokyo", Time.zone.name
      end
      travel_to Time.utc(2027, 1, 1) do
        PostDueSchedulesJob.perform_now
        assert_equal [ date ], posted_dates(item)
      end
    end
  end

  # Los Angeles loses one hour on March 8 and repeats one on November 1.
  [ [ Time.utc(2026, 3, 8, 8), 23 ], [ Time.utc(2026, 11, 1, 7), 25 ] ].each do |midnight, length|
    test "daily schedule across a #{length} hour day posts once per local date" do
      date = midnight.to_date
      item = schedule(users(:one), "America/Los_Angeles", date)
      travel_to(midnight - 1.second) do
        PostDueSchedulesJob.perform_now
        assert_empty posted_dates(item)
      end
      length.times do |hour|
        travel_to(midnight + hour.hours) do
          PostDueSchedulesJob.perform_now
          assert_equal [ date ], posted_dates(item)
          assert_equal date + 1, item.reload.date_next
        end
      end
      travel_to(midnight + length.hours) do
        2.times { PostDueSchedulesJob.perform_now }
        assert_equal [ date, date + 1 ], posted_dates(item)
        assert_equal date + 2, item.reload.date_next
      end
    end
  end

  private
    def schedule(user, zone, date)
      user.update!(time_zone: zone)
      plan = PlanLifecycle.create_plan(user, name: "Local dates")
      account = plan.accounts.create!(name: "Bank", type: "checking")
      plan.scheduled_transactions.create!(account: account, category: plan.categories.find_by!(name: "Groceries"),
        amount: -5_000, frequency: "daily", date_first: date, date_next: date)
    end

    def posted_dates(item)
      item.budget.transactions.order(:date).pluck(:date)
    end
end
