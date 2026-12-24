require "securerandom"

class Account < ApplicationRecord
  # The `type` column is a YNAB API field name (spec: Account.type), not
  # Rails single-table inheritance.
  self.inheritance_column = :_type_disabled

  # YNAB account types (spec: AccountType enum in responses).
  TYPES = %w[checking savings cash creditCard lineOfCredit otherAsset otherLiability mortgage autoLoan studentLoan personalLoan medicalDebt otherDebt].freeze
  # Types accepted when creating an account (spec: SaveAccountType enum).
  SAVE_TYPES = %w[checking savings cash creditCard lineOfCredit otherAsset otherLiability].freeze
  # Types whose spending is credit-backed: overspending from these accounts
  # carries as category debt instead of reducing next month's Ready to
  # Assign (spec: AccountType).
  CREDIT_TYPES = %w[creditCard lineOfCredit].freeze
  # Loan types the web form can set up (#66 LOAN-01). Auto Loan and Mortgage
  # have observed setups; the other loan types stay unavailable.
  # [reference, captured 2026-12-01] YNAB's "Mortgages and Loans" group
  # offers exactly these six types, in this order.
  LOAN_TYPES = %w[mortgage autoLoan studentLoan personalLoan medicalDebt otherDebt].freeze

  belongs_to :budget
  # The optional plan category a loan is paired with (#66 LOAN-01). Setup and
  # a later category delete treat the pairing as plain data: nothing is
  # assigned or moved by pairing. A delete moves it to the replacement, or ends
  # it when the replacement is already paired (CategoryRemoval).
  belongs_to :paired_category, class_name: "Category", optional: true
  has_many :transactions, dependent: :destroy
  has_one :transfer_payee, -> { where(deleted: false) }, class_name: "Payee",
    foreign_key: :transfer_account_id, inverse_of: :transfer_account, dependent: :destroy
  # The system-managed Credit Card Payment category funding this card's
  # payments (credit accounts only; YNAB docs: Credit Card Payments guide).
  has_one :payment_category, class_name: "Category", foreign_key: :payment_account_id, inverse_of: :payment_account

  scope :not_deleted, -> { where(deleted: false) }

  before_validation :assign_public_id, on: :create
  before_save :assign_knowledge
  after_create :create_transfer_payee
  after_update :sync_transfer_payee_name, if: :saved_change_to_name?
  after_create :create_payment_category, if: :credit?
  after_update :sync_payment_category_name, if: -> { credit? && saved_change_to_name? }

  validates :name, presence: true
  validates :interest_rate, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 100 }, allow_nil: true
  validates :minimum_payment, numericality: { only_integer: true, greater_than_or_equal_to: 0 }, allow_nil: true
  validates :escrow, numericality: { only_integer: true, greater_than_or_equal_to: 0 }, allow_nil: true

  # The #65 NAV-01 reference capture only establishes the Savings case.
  def star_shortcut_available? = type == "savings" && on_budget? && !closed? && !deleted?

  # Account POST records starting funds in the ledger atomically. Model
  # fixtures/imports can still create raw accounts without inventing
  # historical transactions. Existing records are not backfilled here.
  def self.open!(budget:, attributes:)
    transaction do
      amount = attributes.fetch("balance")
      account = budget.accounts.create!(
        name: attributes["name"], type: attributes["type"],
        on_budget: !(%w[otherAsset otherLiability] + LOAN_TYPES).include?(attributes["type"]),
        interest_rate: attributes["interest_rate"], minimum_payment: attributes["minimum_payment"],
        escrow: attributes["escrow"], paired_category_id: attributes["paired_category_id"]
      )
      payee = budget.payees.not_deleted.find_or_create_named!("Starting Balance")
      # The marked transaction selects its category on every validation,
      # including later amount edits across zero.
      opening = budget.transactions.create!(account: account, payee: payee,
        date: Date.current, amount: amount,
        cleared: "cleared", approved: true, opening_balance: true)
      opening.apply_amounts!(+1)
      account.reload
    end
  end

  LOAN_ACTIVITY = { "fee" => -1, "credit" => 1, "interest" => -1 }.freeze

  # Records a loan Interest, Fee or Credit (#66 LOAN-03). [reference, observed
  # 2026-11-30] each moves only the loan balance: no category, no Ready to
  # Assign. `amount` is a positive milliunit figure; the kind sets the sign.
  # `history` is the browser's UndoHistory. A repeat of the same request_id returns the first row and writes nothing.
  def record_loan_activity!(kind:, amount:, date:, memo: nil, request_id: nil, history: nil)
    raise Blocked, "Interest, fees and credits can only be recorded on a loan." unless loan?
    sign = LOAN_ACTIVITY.fetch(kind) { raise Blocked, "Choose interest, a fee or a credit." }
    raise Blocked, "Enter an amount above zero." unless amount.positive?
    raise Blocked, "The date cannot be in the future." if date > Date.current

    transaction do
      lock!
      raise Blocked, "This account is closed. Reopen it before recording activity." if closed?
      existing = request_id && transactions.find_by(loan_request_id: request_id)
      next existing if existing

      entry = budget.transactions.new(account: self, date: date, amount: sign * amount,
        cleared: "cleared", approved: true, memo: memo.presence, loan_kind: kind, loan_request_id: request_id)
      # [engineering] recording the month's actual interest supersedes its
      # estimated rows (the only reading that does not double-count; the
      # estimate is balance-effective at payment time) — one tracked step.
      replacing = kind == "interest" ? transactions.not_deleted.where(loan_kind: "interest_estimated", date: date.all_month).to_a : []
      # Through the writer so the step is recorded for Undo and Redo.
      TransactionWriter.new(budget, history: history).persist_new!(entry, replacing: replacing)
    end
  end

  # #66 LOAN-08 Slice B side-row kinds: written by TransactionWriter for any
  # payment to a loan (Record Payment, a register or API transfer, a posted
  # schedule; #402),
  # never accepted by the loan activity dialog (LOAN_ACTIVITY keys only).
  LOAN_PAYMENT_SIDE_KINDS = %w[interest_estimated escrow].freeze

  # #66 LOAN-08 escrow on subtype switch. [reference, captured 2026-12-01]
  # saving a mortgage with an escrow amount adds one register line,
  # "-$50.00 Escrow Held / Set aside by your lender", and the amount folds
  # into the balance; saving 0.00 removes the line and restores the
  # balance with no adjustment transaction. [engineering] the payee/memo
  # split ("Escrow Held" / "Set aside by your lender"), the row's date
  # (the save day) and the amount-change behavior (the line tracks the
  # new amount) are unobserved.
  ESCROW_HOLD_KIND = "escrow_hold".freeze
  ESCROW_HOLD_PAYEE = "Escrow Held".freeze
  ESCROW_HOLD_MEMO = "Set aside by your lender".freeze

  # A repeat of the same request_id returns the first row and writes nothing.
  def record_loan_payment!(from_account:, amount:, date:, memo: nil, request_id: nil, history: nil)
    raise Blocked, "Payments can only be recorded on a loan." unless loan?
    raise Blocked, "Enter an amount above zero." unless amount.to_i.positive?
    raise Blocked, "The date cannot be in the future." if date > Date.current
    raise Blocked, "Choose an account to pay from." if from_account.nil?

    transaction do
      lock!
      raise Blocked, "This account is closed. Reopen it before recording a payment." if closed?
      if from_account.id == id || from_account.budget_id != budget_id || !LOAN_PAYMENT_SOURCES.include?(from_account.type) || from_account.deleted?
        raise Blocked, "Payments come from one of this plan's cash or credit accounts."
      end
      raise Blocked, "The account you pay from is closed." if from_account.closed?
      # A consumed request id stays consumed: a match is returned unwritten
      # whether its row is live or soft-deleted by Undo, so a stale or
      # duplicate POST can never resurrect an undone payment, and Redo of the
      # original step stays the only writer of that pair. A deliberate
      # re-record arrives under the form's fresh per-render request id.
      existing = request_id && from_account.transactions.find_by(loan_request_id: request_id)
      next existing if existing

      entry = budget.transactions.new(account: from_account, date: date, amount: -amount.to_i,
        payee: budget.payees.not_deleted.find_or_create_named!("Payment: #{name}"),
        category: paired_category, transfer_account: self,
        cleared: "cleared", approved: true, memo: memo.presence, loan_request_id: request_id)
      begin
        # The writer holds back the estimated interest and escrow, as for any
        # other transfer into a loan (#402).
        TransactionWriter.new(budget, history: history).persist_new!(entry)
      rescue ActiveRecord::RecordNotUnique
        # [engineering] A concurrent same-id submission won the insert between
        # the replay check and the write; its row is the consumed record.
        from_account.transactions.find_by!(loan_request_id: request_id)
      end
    end
  end

  ADJUSTMENT_PAYEE_NAME = "Manual Balance Adjustment".freeze
  CLOSE_ADJUSTMENT_MEMO = "Closed Account".freeze

  class Blocked < StandardError; end

  # The close form carries the balance its dialog showed; a different
  # balance by the time it is posted writes nothing (#405, [engineering]).
  class StaleBalance < Blocked; end

  # Balance changes and closing with a zeroing adjustment work for tracking
  # (TRACK-01, TRACK-02), loan and on-budget accounts (#405). [reference]
  # fixtures/undocumented/accounts/{change_balance,close_account}/.
  def loan?
    LOAN_TYPES.include?(type)
  end

  def tracking?
    !on_budget?
  end

  INFLOW_CATEGORY_TYPES = %w[checking savings cash].freeze

  # #397 [reference: fixtures/undocumented/transactions/add/inflow_rta.json]
  # A checking inflow can be saved as "Inflow: Ready to Assign". [engineering]
  # The app's forms and the CSV import offer it on on-budget checking, savings
  # and cash accounts only. The v1 API and
  # TransactionWriter keep accepting it everywhere (#399). A row that already
  # carries the category (API-created, card opening balance) keeps it as an
  # option so editing another field neither fails nor drops it.
  def inflow_category_option(keeping: nil)
    return keeping if keeping&.internal? && keeping.name == Budget::INFLOW_CATEGORY_NAME && !keeping.deleted

    return unless on_budget? && INFLOW_CATEGORY_TYPES.include?(type)

    budget.categories.not_deleted.find_by(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
  end

  # The memo on a wizard-posted adjustment [reference, captured 2026-12-02:
  # "Entered automatically by YNAB", brand substituted].
  WIZARD_ADJUSTMENT_MEMO = "Entered automatically by Budgetify".freeze

  # What a signed 64-bit amount column holds (#442: AmountRange).
  AMOUNT_RANGE = AmountRange::RANGE
  ADJUSTMENT_TOO_LARGE = "The difference between the new balance and the current balance is too large to record.".freeze

  # Milliunits rounded to a whole cent, halves away from zero. The adjust
  # form's prefilled amount and the server's "unchanged" check share it.
  def self.whole_cents(milliunits)
    cents = (milliunits.abs + 5) / 10 * 10
    milliunits.negative? ? -cents : cents
  end

  # The same amount as plain input text, such as "-100.00".
  def self.whole_cents_text(milliunits)
    cents = whole_cents(milliunits)
    units, fraction = cents.abs.divmod(1000)
    format("%s%d.%02d", ("-" if cents.negative?), units, fraction / 10)
  end

  # Records an auditable Manual Balance Adjustment, dated today, cleared and
  # approved, so the working balance equals target without rewriting history.
  #
  # An on-budget row takes "Inflow: Ready to Assign" [reference:
  # change_balance/adjust_working_balance.json]; tracking and loan rows have no
  # category [reference: change_balance/tracking_todays_balance.json]. The
  # memo is empty unless one is given [reference: both recordings], except a
  # loan's, which stays the payee name. An on-budget row is written like any
  # added row, so a given history makes it one Undo step [engineering].
  def adjust_balance!(target, memo: nil, history: nil)
    memo ||= ADJUSTMENT_PAYEE_NAME if loan?
    # The balance is read again inside the transaction, which holds the write
    # lock: a repeated submit finds the target already reached and writes
    # nothing [engineering].
    transaction do
      reload
      # [reference, captured 2026-12-02] a closed loan still takes Update Balance:
      # the adjustment posts and the loan stays closed. Other closed accounts
      # were not captured, so they stay refused [engineering].
      raise Blocked, "This account is closed. Reopen it before changing its balance." if closed? && !loan?

      delta = target - balance
      next nil if delta.zero?
      # #442 The shared range check; its refusal leaves as Blocked below.
      AmountRange.check!(delta, cleared_balance + delta, message: ADJUSTMENT_TOO_LARGE)

      payee = budget.payees.not_deleted.find_or_create_named!(ADJUSTMENT_PAYEE_NAME)
      entry = budget.transactions.new(account: self, payee: payee, date: Date.current,
        amount: delta, cleared: "cleared", approved: true, memo: memo)
      if on_budget? && !loan?
        entry.category = budget.categories.not_deleted.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
        TransactionWriter.new(budget, history: history).persist_new!(entry)
      else
        entry.save!
        entry.apply_amounts!(+1)
      end
      reload
      entry
    end
  rescue TransactionWriter::Invalid => e
    raise Blocked, e.message
  end

  # #66 LOAN-05: the Update Balance wizard's No path [reference, fixture
  # update_balance/no_creates_adjustment.json]. The wizard's Difference step
  # posts one automatic adjustment, and the same sync leaves the loan's rows
  # Reconciled and stamps last_reconciled_at. All of it commits together or not
  # at all. The balance is read again inside the write lock, so a replay or a
  # stale tab finds the target reached, writes no second adjustment and
  # reconciles nothing; it only advances the Updated timestamp, like Yes.
  # Uncleared and deleted rows are left alone. A closed loan keeps the earlier
  # behavior: the adjustment posts and the loan stays closed, but nothing is
  # reconciled or stamped (reconcile! refuses closed accounts). adjust_balance!
  # reloads this record inside the lock, so closed? is the current state, also
  # when the loan was closed after the wizard opened. Returns the adjustment or nil.
  #
  # Separate and unchanged [pre-existing, unverified]: the adjustment is
  # target-based with no expected-balance guard, so a stale step 4 replayed
  # after an intervening charge posts a second adjustment for the new difference.
  def update_loan_balance!(target, memo:)
    transaction do
      entry = adjust_balance!(target, memo: memo)
      if entry && !closed?
        budget.transactions.not_deleted.where(account_id: id, cleared: "cleared").find_each do |row|
          row.update!(cleared: "reconciled")
        end
        update!(last_reconciled_at: Time.current)
      end
      mark_balance_checked!
      entry
    end
  end

  # #66 LOAN-08 (#298): the Update Balance wizard's Yes path writes no
  # transaction but advances the account's "Updated" timestamp [reference,
  # captured 2026-12-02].
  def mark_balance_checked!
    update!(balance_checked_at: Time.current)
  end

  # #66 LOAN-08 (#302) [reference, captured 2026-12-02]: the payoff
  # celebration appears when the loan's remaining balance reaches $0.00,
  # not only when the loan is closed. Armed once: paid_off_at stays set
  # even if the balance later leaves 0 [engineering, unverified].
  def arm_paid_off!
    update!(paid_off_at: Time.current) if loan? && balance.zero? && paid_off_at.nil?
  end

  # Keeps the one escrow hold line in step with the stored escrow amount:
  # create when an amount appears, retarget when it changes, remove when
  # it goes to zero or the subtype leaves mortgage (removal restores the
  # balance by deleting the line, never by posting a reversal).
  def sync_escrow_hold!(new_amount)
    amount = new_amount.to_i
    transaction do
      # #472 Read inside the write transaction: a line read before it can have
      # been removed already, and this instance's balance can be out of date
      # (the line's account is this instance), so saving it would drop a write
      # made since.
      reload
      row = transactions.not_deleted.find_by(loan_kind: ESCROW_HOLD_KIND)
      if amount <= 0
        next unless row
        row.apply_amounts!(-1)
        row.update!(deleted: true)
      elsif row
        next if row.amount == -amount
        row.apply_amounts!(-1)
        row.update!(amount: -amount)
        row.apply_amounts!(+1)
      else
        payee = budget.payees.not_deleted.find_or_create_named!(ESCROW_HOLD_PAYEE)
        entry = budget.transactions.create!(account: self, payee: payee, date: Date.current,
          amount: -amount, cleared: "cleared", approved: true,
          memo: ESCROW_HOLD_MEMO, loan_kind: ESCROW_HOLD_KIND)
        entry.apply_amounts!(+1)
      end
    end
  end

  RECONCILIATION_PAYEE_NAME = "Reconciliation Balance Adjustment".freeze
  # Wording is Budgetify's own; the audit (#63 REC-02) only says the memo is automatic.
  RECONCILIATION_MEMO = "Entered automatically by Budgetify".freeze

  Reconciliation = Struct.new(:marked, :adjustment, :difference)

  # A reconcile form carries the account's last_reconciled_at as it was when
  # the page was drawn (#63 REC-06, [engineering]). A post whose stamp no longer
  # matches arrives after another reconciliation finished (a double click, a
  # retried request or a second tab), so it writes nothing.
  class AlreadyReconciled < StandardError; end

  # A reconcile form also carries the cleared balance (milliunits) that was
  # shown. If another write changed it since, confirming would lock rows or
  # record an adjustment the user never saw, so nothing is written (#63 REC-06).
  class ClearedBalanceChanged < StandardError
    attr_reader :cleared
    def initialize(cleared)
      @cleared = cleared
      super("The cleared balance changed since it was shown.")
    end
  end

  # The stamp a reconcile form carries: microseconds, UTC, "" when never reconciled.
  def reconciled_stamp = last_reconciled_at&.utc&.iso8601(6).to_s

  # Reconcile (#63 REC-01 to REC-03). Every cleared row becomes reconciled;
  # uncleared rows stay as they are and balances do not change by this step.
  # With an entered statement balance that differs from the cleared balance, one
  # adjustment is recorded for the difference, already reconciled, dated today,
  # in the Ready to Assign category for a cash account (#63 REC-02; confirmed in the
  # reference test account for both directions). Tracking accounts and credit
  # cards leave Ready to Assign alone; a card whose cleared, working or entered
  # balance is, or would become, positive is untested in the reference (the public
  # help says positive cards move Ready to Assign) and is refused with no write. A split counts once, through its parent. Nothing is
  # written unless the whole step succeeds.
  #
  # Every finished reconciliation stamps last_reconciled_at, the "Reconciled
  # ... ago" headline and the API field (#63 REC-06). [reference, 2026-11-23] a
  # second reconcile at an unchanged balance marks nothing and adds no
  # adjustment, yet moves the headline and is its own Undo step; Undo puts the
  # earlier stamp back. So every reconciliation records a step, even an empty one.
  def reconcile!(entered: nil, history: nil, expected_stamp: nil, expected_cleared: nil)
    raise Blocked, "This account is closed. Reopen it before reconciling." if closed?

    # SQLite takes the write lock when this transaction opens, so nothing else
    # writes between the reads and writes below. Everything is read again
    # inside it, from a fresh copy of the account: the instance the request
    # loaded can be stale, and rows or balances changed since then must be
    # reflected in both the marked set and the adjustment. A repeat of the same
    # request finds the cleared balance already equal to the entered one and
    # writes no second adjustment.
    transaction do
      current = self.class.find(id)
      raise Blocked, "This account is closed. Reopen it before reconciling." if current.closed?
      raise AlreadyReconciled if !expected_stamp.nil? && expected_stamp != current.reconciled_stamp
      raise ClearedBalanceChanged.new(current.cleared_balance) if !expected_cleared.nil? && expected_cleared != current.cleared_balance

      difference = entered.nil? ? 0 : entered - current.cleared_balance
      AmountRange.check!(difference, message: ADJUSTMENT_TOO_LARGE)
      if current.credit? && !difference.zero? &&
          [ current.cleared_balance, entered, current.balance, current.balance + difference ].any?(&:positive?)
        raise Blocked, "Adjusting a credit card with a positive or mixed balance is not supported yet. Reconciling when your balance matches is still available."
      end
      rows = budget.transactions.not_deleted.where(account_id: id, cleared: "cleared").to_a
      # Image of the rows before they flip, for the one Undo step recorded below.
      row_ids = UndoSnapshot::Ids.new(rows.map(&:id).sort, [])
      before = UndoSnapshot.take(budget, row_ids).merge(UndoSnapshot.reconciled_image(current)) if history
      rows.each { |row| row.update!(cleared: "reconciled") }

      adjustment = nil
      unless difference.zero?
        payee = budget.payees.not_deleted.find_or_create_named!(RECONCILIATION_PAYEE_NAME)
        adjustment = budget.transactions.create!(account: current, payee: payee, date: Date.current, amount: difference,
          cleared: "reconciled", approved: true, memo: RECONCILIATION_MEMO,
          category: (budget.categories.not_deleted.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME) if current.reconciliation_moves_ready_to_assign?))
        adjustment.apply_amounts!(+1)
      end
      current.reload.update!(last_reconciled_at: Time.current)
      record_reconciliation_step!(history, before, row_ids, adjustment, current) if history
      reload
      Reconciliation.new(rows.size, adjustment, difference)
    end
  rescue TransactionWriter::OutOfRange => e
    # #442 The adjustment would leave the amount range; nothing was written.
    raise Blocked, e.message
  end

  # [reference] REC-05: Undo steps back out of a reconciliation. One step covers
  # every row it marked, the adjustment it created and the reconciled stamp, so
  # one Undo restores the rows to cleared, removes the adjustment and puts the
  # earlier stamp back. [engineering] A step over the size cap is not recorded
  # and the whole history is cleared with a notice (UndoHistory#record!), never
  # cut short.
  def record_reconciliation_step!(history, before, row_ids, adjustment, current)
    ids = row_ids | UndoSnapshot::Ids.new([ adjustment&.id ].compact, [])
    after = UndoSnapshot.take(budget, ids).merge(UndoSnapshot.reconciled_image(current))
    history.record!(kind: "reconcile", before: UndoSnapshot.blank_new_rows(before, after), after: after)
  end
  private :record_reconciliation_step!

  def reconciliation_moves_ready_to_assign?
    on_budget? && !credit?
  end

  # Close zeroes the balance with an adjustment and keeps history, in one
  # database transaction. At zero nothing is written [reference:
  # close_account/zero_balance.json]. A card's payment category and the money
  # in it are not touched [reference: close_account/line_of_credit_zero.json].
  # Closing is not an Undo step; Reopen is the way back.
  #
  # expected_balance is the balance the confirmation showed, in milliunits; nil
  # skips the check (the v1 API). Closing an account that is already closed
  # does nothing, so a repeated submit writes nothing [engineering].
  def close!(expected_balance: nil)
    transaction do
      reload
      next if closed? && !expected_balance.nil?

      raise StaleBalance, "The balance changed after this page was loaded, so the account was not closed." if !expected_balance.nil? && expected_balance != balance

      # [reference, captured 2026-12-01] closing a balanced loan zeroes it via
      # an automatic adjustment ("Adjust Balance & Close"); the adjustment
      # stays after reopening.
      # [reference, #62 export capture 2026-12-04; close_account/nonzero_balance.json]
      # the closing adjustment's memo is "Closed Account".
      adjust_balance!(0, memo: CLOSE_ADJUSTMENT_MEMO)
      unpair_closed_loan! if loan?
      # [engineering] the first close of a loan arms the celebration banner; a
      # later close does not re-arm it once dismissed (observed once in the
      # reference, 2026-12-02).
      update!(closed: true, paid_off_at: (loan? ? (paid_off_at || Time.current) : paid_off_at))
    end
    self
  end

  # Celebration banner: armed by the first close or by the balance
  # reaching $0.00 (#302), shown until dismissed, also after a re-open
  # [reference, spec section 12 and captures 2026-12-02].
  def celebration_banner? = paid_off_at.present? && celebration_dismissed_at.nil?

  # Pairing prompt: a loan with no paired category, until dismissed.
  def pair_banner? = paired_category.nil? && pair_banner_dismissed_at.nil?

  # #66 LOAN-08 [reference, captured 2026-12-01 and 2026-12-02, with and
  # without escrow]: closing a loan UNPAIRS its category and deletes the
  # category's debt payment target. Reopening and re-pairing restore the
  # pairing only, not the target. The loan keeps its rate, minimum payment
  # and escrow. [engineering] a category whose goal is not a debt target
  # keeps it.
  def unpair_closed_loan!
    category = paired_category
    return unless category

    MonthlyTarget.clear!(category) if category.goal_type == "DEBT"
    update!(paired_category_id: nil)
  end
  private :unpair_closed_loan!

  # Reopening returns the account at 0, not its pre-close balance.
  def reopen!
    update!(closed: false)
    self
  end

  # Why this account cannot be deleted, or nil when it can. Deletable only
  # when its sole activity is its opening balance and no budget money sits on
  # its payment category (deleting would otherwise drop assignments silently).
  def delete_blocker
    live = transactions.not_deleted.to_a
    unless live.size == 1 && live.first.opening_balance? && live.first.transfer_account_id.nil? &&
        !Transaction.not_deleted.where(transfer_account_id: id).exists? &&
        !ScheduledTransaction.where(deleted: false).where("account_id = ? OR transfer_account_id = ?", id, id).exists? &&
        !ScheduledSubTransaction.not_deleted.joins(:scheduled_transaction).merge(ScheduledTransaction.not_deleted).where(transfer_account_id: id).exists?
      return "This account has transactions, transfers or scheduled items. Remove them before deleting it."
    end

    category = Category.not_deleted.find_by(payment_account_id: id)
    if category && category.month_categories.where("budgeted <> 0 OR activity <> 0 OR credit_activity <> 0").exists?
      return "Its payment category has money assigned or activity. Move or remove that first so no budget money is lost."
    end
    nil
  end

  def deletable?
    delete_blocker.nil?
  end

  def delete_opening_only!
    transaction do
      # The lookup may predate an edit or a completed delete. Recheck with
      # the current balances and eligibility under the same write lock.
      reload
      raise ActiveRecord::RecordNotFound if deleted?

      reason = delete_blocker
      raise Blocked, reason if reason

      opening = transactions.not_deleted.sole
      opening.apply_amounts!(-1)
      opening.update!(deleted: true)
      Category.not_deleted.where(payment_account_id: id).find_each { |c| c.update!(deleted: true) }
      Payee.not_deleted.where(transfer_account_id: id).find_each { |p| p.update!(deleted: true) }
      update!(deleted: true)
    end
    self
  end

  def credit?
    CREDIT_TYPES.include?(type)
  end

  # Creates (or returns) this credit account's Credit Card Payment
  # category under the plan's "Credit Card Payments" group. YNAB names
  # the category after the account and keeps them paired (YNAB docs:
  # Credit Card Payments guide).
  def ensure_payment_category!
    existing = Category.not_deleted.find_by(payment_account_id: id)
    return existing if existing

    group = budget.category_groups.not_deleted.where(name: Budget::CREDIT_CARD_PAYMENTS_GROUP_NAME).first_or_create!
    group.categories.create!(budget: budget, name: name, payment_account_id: id)
  end
  validates :type, inclusion: { in: TYPES }

  # The side rows linked to a recorded payment, by its request id
  # suffixes (an edit re-generates them as "<rid>#<kind>", "<rid>#<kind>#g2",
  # ... because the unique request-id index counts deleted rows). Payments
  # without a request id predate Slice B and have none.
  def loan_payment_side_rows_for(source)
    return transactions.none if source.loan_request_id.blank?

    # Compare literal, case-sensitive ids (#477). A generated id may extend
    # the exact payment/kind prefix only with "#g" and at least one digit,
    # matching LoanMonth's interpretation of side-row ids.
    sides = transactions.not_deleted
    LOAN_PAYMENT_SIDE_KINDS.map do |kind|
      base = "#{source.loan_request_id}##{kind}"
      sides.where(loan_kind: kind).where(<<~SQL.squish, base: base, generation: "#{base}#g")
        loan_request_id COLLATE BINARY = :base OR (
          substr(loan_request_id, 1, length(:generation)) COLLATE BINARY = :generation
          AND substr(loan_request_id, length(:generation) + 1) GLOB '[0-9]*'
          AND substr(loan_request_id, length(:generation) + 1) NOT GLOB '*[^0-9]*'
        )
      SQL
    end.reduce(:or)
  end

  LOAN_PAYMENT_SIDE_MEMOS = { "interest_estimated" => "Estimated interest", "escrow" => "Escrow held" }.freeze

  # An unsaved estimated-interest or escrow row held back from a loan payment
  # ([reference, audit 2026-12-01]: "Interest Charges This Month — Estimated"
  # and "Escrow Held" lines; the balance moves by exactly payment minus both).
  # `amount` is positive. LoanMonth decides how much each payment holds.
  def build_loan_payment_side_row(kind, amount, date, request_id, cleared)
    budget.transactions.new(account: self, date: date, amount: -amount, cleared: cleared, approved: true,
      memo: LOAN_PAYMENT_SIDE_MEMOS.fetch(kind), loan_kind: kind, loan_request_id: side_row_request_id(request_id, kind))
  end

  # The request id of a new side row of the payment with this request id.
  # Deleted rows keep theirs (the unique index counts them), so it is the next
  # free generation: "<rid>#<kind>", "<rid>#<kind>#g2", ...
  def side_row_request_id(request_id, kind)
    base = "#{request_id}##{kind}"
    rid = base
    n = 2
    while transactions.where(loan_request_id: rid).exists?
      rid = "#{base}#g#{n}"
      n += 1
    end
    rid
  end

  private

    # [engineering] the month's estimated total is derived from the balance at
    # the start of the payment's month (current balance minus every row dated
    # in or after that month): the only reading consistent with both reference
    # figures ($48.75 total before AND after the balance moved). Milliunits,
    # half-up at the cent (YNAB money has no sub-cent precision):
    # 1,000,000 x 5%/12 = 4166.67 milli -> $4.17 = 4170; 9,750,000 x 6%/12 = 48,750.
    # Month-start balance = current balance minus this month's rows; an edit
    # that MOVES a payment across a month boundary also backs the moved row
    # and its replaced side rows out of the pre-month balance (#260 review).
    def estimated_month_interest(date, excluding: [])
      return 0 if interest_rate.nil? || interest_rate <= 0

      (BigDecimal(month_start_balance(date, excluding: excluding).abs.to_s) * interest_rate / 100 / 12 / 10).round(0).to_i * 10
    end

    # The balance at the start of date's month: the current balance minus
    # every row dated in or after that month (see estimated_month_interest).
    # [reference, audit 2026-12-01 s6] the Escrow Held fold is a standing part
    # of the balance, not a month's movement: interest is estimated on the
    # escrow-INCLUSIVE balance ($9,800.00 x 6% / 12 = $49.00, not $48.75), so
    # that row is not backed out even when it is dated in the payment's month.
    # [engineering] a hold row dated in a LATER month than date's month did not
    # exist yet at that month's start, so it is still backed out there.
    def month_start_balance(date, excluding: [])
      carried = excluding.select { |row| row.account_id == id && row.date < date.beginning_of_month }.sum(&:amount)
      # [reference, captured 2026-12-02] a loan opened in the payment's month
      # estimates the same interest as one opened earlier ($56.88 on $9,750 at
      # 7%), so the opening row is part of the month-start balance.
      balance.to_i - carried - transactions.not_deleted.where("date >= ?", date.beginning_of_month)
        .where(opening_balance: [ false, nil ])
        .where("loan_kind IS NULL OR loan_kind <> ? OR date >= ?", ESCROW_HOLD_KIND,
          date.beginning_of_month.next_month).sum(:amount)
    end

    public :estimated_month_interest, :month_start_balance

    # Accounts a loan payment can come from (#66 LOAN-04). [reference, observed
    # 2026-11-30] the From Account picker offers cash and credit accounts.
    LOAN_PAYMENT_SOURCES = %w[checking savings cash creditCard].freeze

    # Records a loan payment (#66 LOAN-04). [reference, observed 2026-11-30] the
    # FULL amount moves: the loan balance drops by the whole payment and the
    # register and loan page show it as one row (no principal/interest split
    # appears per payment; YNAB's estimate copy belongs to its payoff
    # simulator, which stays out of scope). The source register row carries payee
    # "Payment: <loan name>" and the paired category, so the category's
    # Available can go negative; Ready to Assign does not move. The loan side
    # is the transfer mirror (inflow, category-less). A repeat of the same

    def create_payment_category
      ensure_payment_category!
    end

    def sync_payment_category_name
      Category.not_deleted.where(payment_account_id: id).each { |category| category.update!(name: name) }
    end

    def assign_public_id
      self.public_id ||= SecureRandom.uuid
    end

    # Stamps this record with the plan's next knowledge value so delta
    # requests on the accounts list return it (including tombstones) for
    # later last_knowledge_of_server values (spec: delta requests).
    def assign_knowledge
      self.knowledge = budget.next_knowledge!
      knowledge_will_change!
    end

    # YNAB auto-creates a transfer payee for each account; transfers to the
    # account use that payee's id (spec: Account.transfer_payee_id).
    def create_transfer_payee
      budget.payees.create!(name: "Transfer : #{name}", transfer_account: self)
    end

    # Keeps the auto-created transfer payee's name in sync when the account
    # is renamed (issue #30: transfer payees track their account's name).
    def sync_transfer_payee_name
      transfer_payee&.update!(name: "Transfer : #{name}")
    end
end
