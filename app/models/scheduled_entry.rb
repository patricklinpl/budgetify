# Enter Now for one scheduled transaction (#61). The posting is cleared on a
# cash account and uncleared otherwise [reference: YNAB support doc
# "Scheduled Transactions: A Guide" - entered scheduled transactions are
# uncleared, except cash accounts, which are auto-cleared]. Scope is what the audit
# observed (SCHED-01, SCHED-BOUNDARY-01/02, [reference T]): a repeating
# schedule (twiceAMonth vectors; the other frequencies step the anchored cadence). Entering creates ONE uncleared transaction dated the day of entry,
# with the schedule's signed amount, payee, category and memo, and advances
# the retained schedule to its next date. Both changes, and the Undo step that
# reverses them together, commit or roll back as one.
#
# Not grounded by the audit, so refused rather than guessed ([engineering]
# refusals, not reference behavior): "never"
# schedules, split schedules, a transfer schedule's pair, a schedule that is
# due today or past due (the T vectors are future-dated only), and automatic
# entry (SCHED-04, [P/U]).
class ScheduledEntry
  class Unsupported < StandardError; end

  def initialize(plan, history: nil)
    @plan = plan
    @history = history
  end

  # `expected` is the schedule date the caller was shown. A replayed request
  # (double click, resubmit, a second tab) carries a date that is no longer the
  # schedule's next date, so it is refused instead of posting the next occurrence:
  # one request, one occurrence, one balance effect, one advance (SCHED-04,
  # [engineering]: the audit did not observe automatic or repeated entry).
  # The default skips the check for callers that hold the locked row themselves.
  def enter_now!(scheduled, on: Date.current, expected: :unchecked)
    ScheduledTransaction.transaction do
      # lock! reloads the row, so every eligibility check below judges the
      # locked database state, not a copy the caller loaded earlier.
      scheduled.lock!
      check_supported!(scheduled, on)
      check_expected!(scheduled, expected)
      before_sched = sched_image(scheduled)
      writer = TransactionWriter.new(@plan)
      transaction = writer.persist_new!(writer.build(attributes(scheduled, on)))
      scheduled.update!(date_next: scheduled.next_date_after_entry)
      record!(transaction, scheduled, before_sched)
      transaction
    end
  rescue StandardError
    # A rollback does not restore the in-memory attributes of a record updated
    # inside the block; reload so the caller never holds the advanced date.
    scheduled.reload if scheduled.persisted?
    raise
  end

  # Saving an edit that moves a schedule to a past date enters that one
  # occurrence at once, dated the schedule date, and advances one step
  # [reference, observed 2026-11-29: a Monthly schedule edited to Nov 25 posted
  # one uncleared transaction dated Nov 25 and moved to Dec 25]. Only called
  # for a schedule whose single step lands after `on`; one Undo step.
  def enter_past_dated!(scheduled, before_sched, on: Date.current)
    due = scheduled.date_next
    following = scheduled.next_date_after_entry
    raise Unsupported, "That date is too far in the past to enter yet." if due >= on || following.nil? || following <= on

    writer = TransactionWriter.new(@plan)
    transaction = writer.persist_new!(writer.build(attributes(scheduled, due)))
    scheduled.update!(date_next: following)
    record!(transaction, scheduled, before_sched)
    transaction
  end

  private
    def check_supported!(scheduled, on)
      raise Unsupported, "That scheduled transaction is not in this plan." unless scheduled.budget_id == @plan.id && !scheduled.deleted
      raise Unsupported, "A schedule that never repeats cannot be entered yet." if scheduled.frequency == "never"
      raise Unsupported, "Split scheduled transactions cannot be entered yet." if scheduled.scheduled_sub_transactions.not_deleted.exists?
      raise Unsupported, "Transfer schedules cannot be entered yet." if scheduled.transfer_account_id
      raise Unsupported, "Only schedules dated after today can be entered yet." unless scheduled.date_next > on
    end

    def check_expected!(scheduled, expected)
      return if expected == :unchecked
      return if expected.to_s == scheduled.date_next.iso8601

      raise Unsupported, "That scheduled transaction was already entered or has changed. Reload the register to see its next date."
    end

    def attributes(scheduled, on)
      {
        "account_id" => scheduled.account.public_id, "date" => on.iso8601, "amount" => scheduled.amount,
        "memo" => scheduled.memo, "cleared" => (scheduled.account.type == "cash" ? "cleared" : "uncleared"), "payee_id" => scheduled.payee&.public_id,
        "category_id" => scheduled.category&.public_id, "flag_color" => scheduled.flag_color
      }.compact
    end

    def sched_image(scheduled) = { scheduled.id.to_s => scheduled.attributes.slice(*UndoSnapshot::SCHED_FIELDS).as_json }

    def record!(transaction, scheduled, before_sched)
      return if @history.nil?

      ids = UndoSnapshot.reachable(transaction)
      after = UndoSnapshot.take(@plan, ids).merge("sched" => sched_image(scheduled.reload))
      before = UndoSnapshot.blank_new_rows(UndoSnapshot.take(@plan, UndoSnapshot::Ids.new([], [])), after).merge("sched" => before_sched)
      @history.record!(kind: :enter, before: before, after: after)
    end
end
