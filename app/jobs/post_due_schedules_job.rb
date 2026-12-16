# Hourly trigger for automatic posting of scheduled transactions (#398); see
# config/recurring.yml. Safe to run twice or concurrently: ScheduledPosting
# rechecks each schedule under its row lock.
class PostDueSchedulesJob < ApplicationJob
  def perform
    ScheduledPosting.run!
  end
end
