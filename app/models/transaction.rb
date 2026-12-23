require "securerandom"

class Transaction < ApplicationRecord
  # YNAB cleared statuses (spec: TransactionClearedStatus).
  CLEARED_STATUSES = %w[cleared uncleared reconciled].freeze
  # YNAB flag colors (spec: TransactionFlagColor; "" means unflagged).
  FLAG_COLORS = %w[red orange yellow green blue purple].freeze

  belongs_to :budget
  belongs_to :account
  belongs_to :payee, optional: true
  belongs_to :category, optional: true
  belongs_to :transfer_account, class_name: "Account", optional: true
  belongs_to :transfer_transaction, class_name: "Transaction", optional: true
  belongs_to :matched_transaction, class_name: "Transaction", optional: true
  has_many :sub_transactions, -> { not_deleted.order(:created_at) }, inverse_of: :parent_transaction
  has_many :all_sub_transactions, class_name: "SubTransaction", inverse_of: :parent_transaction, dependent: :destroy

  scope :not_deleted, -> { where(deleted: false) }

  # #457 Read-only check, used by `bin/rails splits:check`: the live rows whose
  # live lines do not add up to the row's amount. Each carries `lines_sum`. It
  # changes nothing; rows stored that way stay as they are until a person
  # repairs them in the split editor.
  scope :unbalanced_splits, -> {
    sums = SubTransaction.not_deleted.group(:transaction_id).select("transaction_id, SUM(amount) AS lines_sum")
    not_deleted.joins("INNER JOIN (#{sums.to_sql}) line_sums ON line_sums.transaction_id = transactions.id")
      .where("transactions.amount <> line_sums.lines_sum")
      .select("transactions.*", "line_sums.lines_sum AS lines_sum")
  }

  before_validation :assign_public_id, on: :create
  before_validation :set_opening_balance_category, if: :opening_balance?
  before_save :assign_knowledge

  validates :date, presence: true
  validates :cleared, inclusion: { in: CLEARED_STATUSES }
  validates :flag_color, inclusion: { in: FLAG_COLORS }, allow_nil: true
  validate :loan_activity_stays_category_less, if: -> { loan_kind.present? }

  # The plan month (first of month) this transaction belongs to (spec:
  # month scoping on plan-month transaction lists).
  def month
    date&.beginning_of_month
  end

  # A row written by Account#adjust_balance! (#66 LOAN-08 item 8): the payee
  # is the fixed adjustment payee. Such rows open the Edit Balance
  # Adjustment editor, not the ordinary transaction editor [reference,
  # captured 2026-12-02: the adjustment row opens its own dialog].
  def balance_adjustment?
    payee.present? && NameCheck.key(payee.name) == NameCheck.key(Account::ADJUSTMENT_PAYEE_NAME)
  end

  # Adjusts the account balance and the category's month activity for this
  # transaction by the given sign (+1 applies, -1 reverses). Cleared and
  # reconciled transactions count toward the cleared balance; uncleared
  # ones toward the uncleared balance (spec: Account balances). Category
  # activity feeds the month's rollup (spec: MonthSummary.activity and
  # MonthSummary.income via the internal Inflow category).
  def apply_amounts!(sign)
    delta = amount.to_i * sign
    part = cleared == "uncleared" ? :uncleared_balance : :cleared_balance
    # #442 the shared range check, before any total changes.
    AmountRange.check!(account.balance + delta, account[part] + delta, message: AmountRange::ACCOUNT_BALANCE)
    account.balance += delta
    account[part] += delta
    account.save!

    # #66 LOAN-08 (#302) [reference, captured 2026-12-02]: a nonzero row that
    # brings a loan to $0.00 arms the payoff celebration. Zero-amount rows
    # (e.g. a $0 opening) do not [engineering, unverified].
    account.arm_paid_off! unless delta.zero?

    # Credit-account activity (spending or a payment transfer in) changes
    # the card's derived Credit Card Payment category, so its knowledge is
    # stamped for delta requests on category lists.
    budget.categories.not_deleted.where.not(payment_account_id: nil).find_each do |payment_category|
      payment_category.update_column(:knowledge, budget.next_knowledge!)
    end

    return if category.nil? || sub_transactions.exists?

    month_category = category.month_categories.find_or_initialize_by(month: month)
    month_category.apply_activity_delta!(delta, credit: account.credit?)
  end

  LOAN_ROW_LOCKED = "A loan interest, fee or credit has no category, payee transfer or split; only its amount, date, memo, cleared state and flag can change.".freeze

  private
    def loan_activity_stays_category_less
      errors.add(:base, LOAN_ROW_LOCKED) if category_id || transfer_account_id || transfer_transaction_id
    end

    # Only newly created, explicitly marked opening entries use this rule.
    # Existing debt must not remove assignable cash; a positive card
    # opening does add cash. Recompute on edits across zero, independent
    # of the current payee name. Tracking openings remain outside RTA.
    def set_opening_balance_category
      self.category = if account&.on_budget? && (!account.credit? || amount.to_i.positive?)
        budget.categories.not_deleted.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
      end
    end

    def assign_public_id
      self.public_id ||= SecureRandom.uuid
    end

    # Stamps this record with the plan's next knowledge value so delta
    # requests on transaction lists return it (spec:
    # last_knowledge_of_server).
    def assign_knowledge
      self.knowledge = budget.next_knowledge!
      knowledge_will_change!
    end
end
