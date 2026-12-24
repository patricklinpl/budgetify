# Posts scheduled transactions whose date has arrived (#398). Run hourly by
# PostDueSchedulesJob; page views never post.
#
# Each due schedule posts ONE row, dated its date_next and unapproved
# [reference: fixtures/undocumented/scheduled/validation/past_date_no_amount.json],
# and then moves to its first date after `on`. When several dates were missed,
# the ones after date_next are skipped, not posted: a schedule created with a
# first date of Nov 1 and recorded on Dec 15 has one Nov 1 row and a next date
# of Jan 1, with no Dec 1 row [reference]. Applying the same rule to dates
# missed while the app was down is [inferred]. A "never" schedule posts once
# and is soft-deleted, as with Enter Now.
#
# Undoing Enter Now on an overdue schedule puts date_next back, which makes the
# schedule due again, so the next run posts it.
#
# A split schedule posts with its lines (#407, see ScheduledEntry). Schedules
# whose account, transfer account or a line's transfer account is deleted or
# closed, whose lines do not add up to the amount, or whose plan is deleted,
# are left as they are [engineering]. No Undo step is recorded [engineering].
class ScheduledPosting
  def self.run!(on: Date.current) = new(on).run!

  def initialize(on)
    @on = on
  end

  def run!
    due_ids.each do |id|
      post(id)
    rescue StandardError => e
      # Ids and the error class only: messages can carry names or amounts.
      Rails.logger.error("ScheduledPosting: scheduled transaction #{id} was not posted (#{e.class})")
    end
  end

  private
    def due_ids
      ScheduledTransaction.not_deleted.where(date_next: ..@on).order(:date_next, :id).pluck(:id)
    end

    # One database transaction per schedule. The id list may be stale by now
    # (another run, or Enter Now), so everything is judged on the row as read
    # inside it. SQLite has no row locks (`lock` adds nothing): Rails opens its
    # transactions as IMMEDIATE, so only one writer is inside at a time.
    def post(id)
      ScheduledTransaction.transaction do
        scheduled = ScheduledTransaction.lock.find_by(id: id)
        next unless scheduled

        unless postable?(scheduled)
          # Skipped without advancing, so it blocks nothing else; ids only.
          Rails.logger.error("ScheduledPosting: scheduled transaction #{id} was skipped (transfer payee without matching account)") if mismatch?(scheduled)
          next
        end

        ScheduledEntry.new(scheduled.budget).post_due!(scheduled, on: @on)
      end
    end

    def mismatch?(scheduled)
      !scheduled.deleted && ScheduledEntry.refusal(scheduled) == ScheduledEntry::PAYEE_TRANSFER_MISMATCH
    end

    def postable?(scheduled)
      return false if scheduled.deleted || scheduled.date_next > @on || scheduled.budget.deleted
      !scheduled.account.deleted && ScheduledEntry.refusal(scheduled).nil?
    end
end
