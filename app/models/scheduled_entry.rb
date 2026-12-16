# Posts one occurrence of a scheduled transaction: Enter Now (#61) and, through
# ScheduledPosting, the automatic posting of a schedule whose date has come
# (#398), and a new or edited schedule saved with a date of today or earlier
# (#406). The posting is cleared on a
# cash account and uncleared otherwise [reference: YNAB support doc
# "Scheduled Transactions: A Guide" - entered scheduled transactions are
# uncleared, except cash accounts, which are auto-cleared]. Scope is what the audit
# observed (SCHED-01, SCHED-BOUNDARY-01/02, [reference T]): a repeating
# schedule (all frequencies, including twiceAMonth, step the cadence anchored
# on date_first). Enter Now rows are approved [reference: every recording in
# fixtures/undocumented/scheduled/enter_now/ has accepted: true]; rows posted
# for a date that has come are not. Entering creates ONE uncleared transaction dated the day of entry,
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
# account was deleted, and a schedule whose account or transfer account is
# closed (as the posting job).
#
# A schedule that is due today or overdue can be entered too, so none is ever
# stuck if the posting job has not run yet [engineering]. That posting is the
# one the job would write: dated date_next instead of the day of entry, and
# the schedule moves to its first date after today (see ScheduledPosting for
# the missed-dates rule). Enter Now and a save in the schedule editor record
# an Undo step; the posting job does not.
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
      check_supported!(scheduled)
      check_expected!(scheduled, expected)
      before_sched = sched_image(scheduled)
      transaction = scheduled.date_next > on ? post!(scheduled, on, scheduled.next_date_after_entry, "approved" => true) : post_due!(scheduled, on: on, approved: true)
      record!(:enter, transaction, scheduled, before_sched)
      transaction
    end
  rescue StandardError
    # A rollback does not restore the in-memory attributes of a record updated
    # inside the block; reload so the caller never holds the advanced date.
    scheduled.reload if scheduled.persisted?
    raise
  end

  # Posts the row for a schedule with date_next <= `on`, dated date_next and
  # moves the schedule to its first date after `on`. The row is unapproved
  # [reference: scheduled/validation/past_date_no_amount.json] unless Enter Now
  # asks for an approved one. The caller holds the row lock and the database
  # transaction, and has checked that it is still due.
  def post_due!(scheduled, on: Date.current, approved: false)
    following = ScheduledTransaction.step_after(scheduled.frequency, scheduled.date_first, on)
    post!(scheduled, scheduled.date_next, following, "approved" => approved)
  end

  # Saving a new schedule, or an edit, whose chosen date is today or earlier
  # posts that one occurrence at once, by the same rule as the posting job
  # [reference for a past date: a Monthly schedule first dated Nov 1 and saved
  # on Dec 15 has one Nov 1 row and a next date of Jan 1; engineering for
  # today]. The caller has saved the schedule with date_next on that date and
  # holds the database transaction; `before_sched` is the schedule's image
  # from before the save, so one Undo step reverses the save and the row.
  def post_saved!(scheduled, before_sched, kind:, on: Date.current)
    check_supported!(scheduled)
    transaction = post_due!(scheduled, on: on)
    record!(kind, transaction, scheduled, before_sched)
    transaction
  end

  private
    # A repeating schedule moves to `following`. A "never" schedule has no
    # next date: its one occurrence is now posted, so it leaves the list
    # [reference T, 2026-11-23: a future Never record disappeared from
    # Scheduled Transactions when entered; Undo restored it]. Soft-deleting
    # keeps the row for Undo, which restores every guarded field.
    def post!(scheduled, date, following, extra = {})
      writer = TransactionWriter.new(@plan)
      transaction = writer.persist_new!(writer.build(attributes(scheduled, date).merge(extra)))
      following ? scheduled.update!(date_next: following) : scheduled.update!(deleted: true)
      transaction
    end

    def check_supported!(scheduled)
      raise Unsupported, "That scheduled transaction is not in this plan." unless scheduled.budget_id == @plan.id
      raise Unsupported, ALREADY_GONE if scheduled.deleted
      raise Unsupported, "Split scheduled transactions cannot be entered yet." if scheduled.scheduled_sub_transactions.not_deleted.exists?
      raise Unsupported, "The transfer account of that schedule was deleted, so it cannot be entered." if scheduled.transfer_account&.deleted
      raise Unsupported, "The account of that schedule is closed, so it cannot be entered." if scheduled.account.closed?
      raise Unsupported, "The transfer account of that schedule is closed, so it cannot be entered." if scheduled.transfer_account&.closed?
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

    def record!(kind, transaction, scheduled, before_sched)
      return if @history.nil?

      writer = TransactionWriter.new(@plan)
      # A transfer to a loan posts with its interest and escrow rows (#402).
      ids = writer.loan_rows_for(transaction).reduce(UndoSnapshot.reachable(transaction)) { |memo, row| memo | UndoSnapshot.reachable(row) }
      after = UndoSnapshot.take(@plan, ids).merge("sched" => sched_image(scheduled.reload))
      before = UndoSnapshot.blank_new_rows(UndoSnapshot.take(@plan, UndoSnapshot::Ids.new([], [])), after).merge("sched" => before_sched)
      @history.record!(kind: kind, before: before, after: after)
    end
end
