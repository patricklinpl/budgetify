# Hourly trigger for automatic posting of scheduled transactions (#398); see
# config/recurring.yml. Safe to run twice or concurrently: ScheduledPosting
# rechecks each schedule inside its own database transaction, and Rails'
# immediate SQLite transactions serialize the runs.
class PostDueSchedulesJob < ApplicationJob
  def perform
    ScheduledPosting.run!
  end
end
