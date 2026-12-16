# Enter Now for one scheduled transaction (#61). The posting is cleared on a
# cash account and uncleared otherwise [reference: YNAB support doc
# "Scheduled Transactions: A Guide" - entered scheduled transactions are
# uncleared, except cash accounts, which are auto-cleared]. Scope is what the audit
# observed (SCHED-01, SCHED-BOUNDARY-01/02, [reference T]): a repeating
# schedule (all frequencies, including twiceAMonth, step the cadence anchored
# on date_first). Entering creates ONE uncleared transaction dated the day of entry,
# with the schedule's signed amount, payee, category and memo, and advances
# the retained schedule to its next date. Both changes, and the Undo step that
# reverses them together, commit or roll back as one.
#
# Two more shapes the audit executed (2026-11-23, [reference T]):
# - A "never" schedule posts its one occurrence and leaves the schedule list
#   (soft-deleted, no retained row); Undo restores it.
# - A transfer schedule posts the transfer and its counterpart in the other
#   account (Cash outflow 10, Savings inflow 10) and advances; Undo removes
#   the pair and restores the schedule.
#
# Not grounded by the audit, so refused rather than guessed ([engineering]
# refusals, not reference behavior): split schedules, a transfer whose other
# account was deleted, a schedule that is due today or past due (the T
# vectors are future-dated only), and automatic entry (SCHED-04, [P/U]).
class ScheduledEntry
  class Unsupported < StandardError; end

  # A deleted schedule, including a "never" schedule whose one occurrence
  # was already entered (a replayed Enter Now lands here).
  ALREADY_GONE = "That scheduled transaction was already entered or deleted. Nothing was changed.".freeze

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
      retire_or_advance!(scheduled)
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
      raise Unsupported, "That scheduled transaction is not in this plan." unless scheduled.budget_id == @plan.id
      raise Unsupported, ALREADY_GONE if scheduled.deleted
      raise Unsupported, "Split scheduled transactions cannot be entered yet." if scheduled.scheduled_sub_transactions.not_deleted.exists?
      raise Unsupported, "The transfer account of that schedule was deleted, so it cannot be entered." if scheduled.transfer_account&.deleted
      raise Unsupported, "Only schedules dated after today can be entered yet." unless scheduled.date_next > on
    end

    # A repeating schedule moves to its next date. A "never" schedule has
    # none: its one occurrence is now posted, so it leaves the list
    # [reference T, 2026-11-23: a future Never record disappeared from
    # Scheduled Transactions when entered; Undo restored it]. Soft-deleting
    # keeps the row for Undo, which restores every guarded field.
    def retire_or_advance!(scheduled)
      following = scheduled.next_date_after_entry
      following ? scheduled.update!(date_next: following) : scheduled.update!(deleted: true)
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
        "category_id" => scheduled.category&.public_id, "flag_color" => scheduled.flag_color,
        # A transfer posts through the writer's transfer path, which creates
        # and links the counterpart in the other account (sync_transfer!).
        "transfer_account_id" => scheduled.transfer_account&.public_id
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
