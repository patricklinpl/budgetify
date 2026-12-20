require "securerandom"

class Budget < ApplicationRecord
  include KnowledgeCounter

  belongs_to :user
  has_many :accounts, dependent: :destroy
  has_many :payees, dependent: :destroy
  has_many :category_groups, dependent: :destroy
  has_many :categories, dependent: :destroy
  has_many :money_movements, dependent: :destroy
  has_many :money_movement_groups, dependent: :destroy
  has_many :transactions, dependent: :destroy
  has_many :scheduled_transactions, dependent: :destroy
  has_many :plan_month_notes, dependent: :destroy
  has_many :saved_views, -> { order(:id) }, dependent: :destroy

  # YNAB's built-in internal group/category: the "Inflow: Ready to Assign"
  # category is internal and not assignable via the API (spec: Category
  # internal flag; issue #29).
  INTERNAL_GROUP_NAME = "Internal Master Category"
  INFLOW_CATEGORY_NAME = "Inflow: Ready to Assign"
  # YNAB's system-managed group holding one Credit Card Payment category
  # per credit account (YNAB docs: Credit Card Payments guide).
  CREDIT_CARD_PAYMENTS_GROUP_NAME = "Credit Card Payments"

  scope :not_deleted, -> { where(deleted: false) }

  # #65 FLAG-01 [reference]: six flags whose names default to the color names; an
  # empty name restores the default. [engineering] A name is at most
  # FLAG_NAME_LIMIT characters (the reference limit was not observed) and
  # duplicates are allowed (not observed).
  FLAG_NAME_LIMIT = 50
  validate :flag_names_are_valid

  # The plan's custom name for a flag color, or nil when it uses the default.
  def custom_flag_name(color)
    flag_names.to_h[color.to_s].presence
  end

  # What the menu, the row and search show for a flag color.
  def flag_label(color)
    custom_flag_name(color) || color.to_s.capitalize
  end

  # Replaces the custom names from a color => text map. Blank restores the default.
  def assign_flag_names(raw)
    raw = raw.to_h.stringify_keys
    self.flag_names = Transaction::FLAG_COLORS.each_with_object({}) do |color, names|
      text = raw.key?(color) ? raw[color].to_s.squish : flag_names.to_h[color].to_s
      names[color] = text if text.present?
    end
  end

  before_validation :assign_public_id, on: :create
  before_save :assign_knowledge
  after_create :create_internal_category_group
  # Month summaries carry amounts formatted in the plan's currency (#426).
  after_update :stamp_month_summaries!, if: :saved_change_to_currency_format?
  validates :name, presence: true
  validates :expected_income, numericality: { only_integer: true, greater_than_or_equal_to: 0 }

  # Expected Income (#413): the plan's one note of what it expects to earn,
  # shown in every current month. [reference] the recorded write has the plan and
  # the amount, no month. A note only: no money, month, category, account or
  # transaction changes. [engineering] The plan's knowledge and the v1 API do not
  # change: the OpenAPI spec has no field for it, so the column is written
  # without callbacks (assign_knowledge would bump the delta counter).
  # The value is read again inside the write transaction. Saving the value it
  # already has writes nothing and records no Undo step. Returns true when written.
  def save_expected_income!(amount, history: nil)
    Budget.transaction do
      before = Budget.uncached { Budget.where(id: id).pick(:expected_income) }
      next false if before == amount

      update_columns(expected_income: amount)
      history&.record!(kind: :expected_income, before: UndoSnapshot.expected_income_image(before), after: UndoSnapshot.expected_income_image(amount))
      true
    end
  end

  # The next knowledge value for this plan's resources. YNAB delta requests
  # under /v1/plans/{plan_id}/... are evaluated against this counter;
  # child entities stamp their knowledge from it.
  def next_knowledge!
    # A child write is also a plan change. Keep both summary metadata
    # and the documented plans-list delta extension current. Reads use
    # update_column(:last_used_at) and do not call this method. Both
    # counters commit together, and with the caller's transaction if any.
    reserve_knowledge!(1).end
  end

  # Reserve consecutive, distinct values for a caller's bulk write (#484).
  # Bulk callers stamp inside the block, so the new cursor and the rows
  # carrying those values become visible together.
  def reserve_knowledge!(count)
    raise ArgumentError, "a bulk reservation needs a write block" if count > 1 && !block_given?

    transaction do
      last = increment_server_knowledge!(by: count, updated_at: Time.current, knowledge: user.next_server_knowledge!(by: count))
      range = (last - count + 1)..last
      yield range if block_given?
      range
    end
  end

  # For writes that belong to the month summaries but touch no row with a
  # knowledge value of its own: the months delta sees them through the
  # internal category [engineering] (#426).
  def stamp_month_summaries!
    categories.find_by(internal: true, name: INFLOW_CATEGORY_NAME)&.update_column(:knowledge, next_knowledge!)
  end

  # The plan's persisted currency format (spec: CurrencyFormat schema).
  # Falls back to the USD default when none is stored; settings become
  # user-editable with a later issue.
  def currency_format
    stored = self[:currency_format]
    return CurrencyFormat.default if stored.blank?

    CurrencyFormat.new(**stored.symbolize_keys)
  end

  # The same month range is used by summaries and the month endpoints.
  # Historical transactions/assignments can predate plan creation.
  def first_month
    assigned = MonthCategory.joins(:category).where(categories: { budget_id: id }).minimum(:month)
    earliest_transaction = transactions.not_deleted.minimum(:date)&.beginning_of_month
    [ created_at.to_date.beginning_of_month, assigned, earliest_transaction, Date.current.beginning_of_month ].compact.min
  end

  def last_month
    Date.current.beginning_of_month
  end

  # #66 LOAN-08 [reference-inferred]: true until the simulator banner is dismissed anywhere in this plan.
  def simulator_banner? = simulator_banner_dismissed_at.nil?

  private
    def assign_public_id
      self.public_id ||= SecureRandom.uuid
    end

    # Stamps this record with the user's next global knowledge value so
    # delta requests on the plans list return it (including tombstones)
    # for later last_knowledge_of_server values.
    def assign_knowledge
      self.knowledge = user.next_server_knowledge!
      knowledge_will_change!
    end

    # Creates the plan's built-in internal category group and its "Inflow:
    # Ready to Assign" category (spec: internal categories).
    def create_internal_category_group
      group = category_groups.create!(name: INTERNAL_GROUP_NAME, internal: true, hidden: true)
      group.categories.create!(budget: self, name: INFLOW_CATEGORY_NAME, internal: true, hidden: true)
    end

    def flag_names_are_valid
      long = flag_names.to_h.select { |_color, name| name.to_s.size > FLAG_NAME_LIMIT }.keys
      errors.add(:base, "A flag name can be at most #{FLAG_NAME_LIMIT} characters.") if long.any?
    end
end
