require "securerandom"

class ScheduledTransaction < ApplicationRecord
  # YNAB scheduled transaction frequencies (spec:
  # ScheduledTransactionFrequency).
  FREQUENCIES = %w[
    never daily weekly everyOtherWeek twiceAMonth every4Weeks monthly
    everyOtherMonth every3Months every4Months twiceAYear yearly everyOtherYear
  ].freeze
  DAY_STEPS = { "daily" => 1, "weekly" => 7, "everyOtherWeek" => 14, "every4Weeks" => 28 }.freeze
  MONTH_STEPS = { "monthly" => 1, "everyOtherMonth" => 2, "every3Months" => 3, "every4Months" => 4, "twiceAYear" => 6, "yearly" => 12, "everyOtherYear" => 24 }.freeze
  FLAG_COLORS = Transaction::FLAG_COLORS

  belongs_to :budget
  belongs_to :account
  belongs_to :payee, optional: true
  belongs_to :category, optional: true
  belongs_to :transfer_account, class_name: "Account", optional: true
  has_many :scheduled_sub_transactions, -> { order(:created_at, :id) }, dependent: :destroy, inverse_of: :scheduled_transaction

  scope :not_deleted, -> { where(deleted: false) }

  before_validation :assign_public_id, on: :create
  before_save :assign_knowledge

  validates :date_first, :date_next, presence: true
  validates :memo, length: { maximum: 500 }
  validates :frequency, inclusion: { in: FREQUENCIES }
  validates :flag_color, inclusion: { in: FLAG_COLORS }, allow_nil: true

  # Anchored occurrences preserve month-end intent (Jan 31 -> Feb 28 ->
  # Mar 31). Twice-monthly uses the same anchor as stepping: with a =
  # first.day (or first.day - 15 after the 15th), occurrences fall on day a
  # and day a + 15 of each month, each held to the month end [inferred from
  # fixtures/undocumented/scheduled/enter_now/twice_a_month_31_*.json].
  def self.occurrence(first, frequency, index)
    return first + DAY_STEPS.fetch(frequency) * index if DAY_STEPS.key?(frequency)
    if frequency == "twiceAMonth"
      anchor = first.day <= 15 ? first.day : first.day - 15
      # A first date after the 15th is the second slot of its first month.
      slot = index + (first.day <= 15 ? 0 : 1)
      month = first.beginning_of_month.advance(months: slot / 2)
      day = slot.even? ? anchor : anchor + 15
      return Date.new(month.year, month.month, [ day, month.end_of_month.day ].min)
    end

    return first.advance(months: MONTH_STEPS.fetch(frequency) * index) if MONTH_STEPS.key?(frequency)
    first
  end

  # Thin helper for the first == current case (the SCHED-03 vectors). All
  # stepping goes through step_after, which anchors on date_first; a saved
  # schedule whose date_next drifted is corrected on its next step
  # [engineering].
  def self.next_twice_a_month(date)
    step_after("twiceAMonth", date, date)
  end

  # Next date after entering the occurrence now due at date_next, for every
  # frequency but "never". Every frequency steps the anchored cadence from
  # date_first, so a drifted date_next does not change the schedule's days
  # [reference, observed 2026-11-29: Monthly anchored Jan 31 entered to Feb 28,
  # then Mar 31]. Returns nil when there is no next occurrence ("never").
  def next_date_after_entry
    self.class.step_after(frequency, date_first, date_next)
  end

  # The first occurrence after `current`. The walk starts just before
  # `current` instead of at `first`, so it takes a few steps however old
  # `first` is.
  def self.step_after(frequency, first, current)
    return nil if frequency == "never"

    index = index_before(first, frequency, current)
    index += 1 while occurrence(first, frequency, index) <= current
    occurrence(first, frequency, index)
  end

  # An index whose occurrence is not after `current`, or 0: every lower index
  # is then not after it either.
  def self.index_before(first, frequency, current)
    index = if (days = DAY_STEPS[frequency])
      (current - first).to_i / days
    else
      months = (current.year * 12 + current.month) - (first.year * 12 + first.month) - 1
      frequency == "twiceAMonth" ? months * 2 : months / MONTH_STEPS.fetch(frequency)
    end
    [ index, 0 ].max
  end
  private_class_method :index_before

  def recompute_date_next!
    return if date_first.nil?

    self.date_next = date_first
    return unless FREQUENCIES.include?(frequency) && frequency != "never"

    index = 0
    while date_next < Date.current
      index += 1
      self.date_next = self.class.occurrence(date_first, frequency, index)
    end
  end

  # A schedule with live lines is a split (#407): its amount is the lines'
  # total and it has no category of its own.
  def split? = scheduled_sub_transactions.not_deleted.exists?

  # The lines in their stored order, which is the order they are posted in.
  def lines = scheduled_sub_transactions.not_deleted.reorder(:id)

  # Whether the register shows Enter Now for this row (#61 UI slice 2). The
  # same eligibility ScheduledEntry enforces, minus the plan/deleted checks
  # the listing already guarantees. [engineering] presentation of the entry
  # point; the engine remains the authority.
  def enterable_now?
    others = [ transfer_account, *lines.includes(:transfer_account).filter_map(&:transfer_account) ].compact
    !account.closed? && others.none? { |other| other.deleted || other.closed? } && date_next.present?
  end

  private
    def assign_public_id
      self.public_id ||= SecureRandom.uuid
    end

    # Stamps this record with the plan's next knowledge value so delta
    # requests on scheduled-transaction lists return it (spec:
    # last_knowledge_of_server).
    def assign_knowledge
      self.knowledge = budget.next_knowledge!
      knowledge_will_change!
    end
end
