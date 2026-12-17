require "securerandom"

class Category < ApplicationRecord
  # YNAB goal types (spec: Category.goal_type enum).
  GOAL_TYPES = %w[TB TBD MF NEED DEBT].freeze

  belongs_to :budget
  belongs_to :category_group
  has_many :saved_view_categories, dependent: :destroy
  # Set on system-managed Credit Card Payment categories: the credit
  # account whose payments this category funds (YNAB docs: Credit Card
  # Payments guide). Nil on ordinary categories.
  belongs_to :payment_account, class_name: "Account", optional: true, inverse_of: :payment_category
  # The loan account this category is paired with, when it is one (#66
  # LOAN-01). The pairing is plain data (see Account#paired_category). A
  # category delete moves it to the replacement, or ends it when the
  # replacement is already paired with another loan (CategoryRemoval). A paired category carries the loan's
  # payments and its Debt Payment Target (LOAN-06).
  has_one :paired_loan_account, class_name: "Account", foreign_key: :paired_category_id, inverse_of: :paired_category
  has_many :month_categories, dependent: :destroy

  scope :not_deleted, -> { where(deleted: false) }
  # The order a person sees: group position and id, then category position and
  # id (#411 [engineering]). Old data holds equal or empty positions; the id
  # settles them, and PlanOrder renumbers with the same rule.
  scope :in_plan_order, -> {
    joins(:category_group).order("category_groups.position", "category_groups.id", "categories.position", "categories.id")
  }

  # True while an open, non-deleted loan account is paired with this
  # category (#66 LOAN-06): the category can hold a Debt Payment Target.
  def loan_paired?
    paired_loan_account.present? && !paired_loan_account.closed? && !paired_loan_account.deleted?
  end

  before_validation :assign_public_id, on: :create
  # Categories made outside the group dialog (Fresh Start, card payment
  # categories, the API) append in creation order; the dialog places its
  # category at the top of the group itself [reference] (#56 CAT-01).
  before_validation on: :create do
    self.position ||= (category_group.categories.maximum(:position) || 0) + 1 if category_group
  end
  before_save :assign_knowledge

  validates :name, presence: true
  validates :goal_type, inclusion: { in: GOAL_TYPES }, allow_nil: true

  # Credit Card Payment categories hold no categorized transactions
  # (spec: SaveTransaction.category_id); their activity is derived from
  # funded credit spending and payments (CreditCardFunding).
  def payment?
    payment_account_id.present?
  end

  # The per-month amounts record for a plan month (unsaved when the month
  # has no explicit assignment yet; spec: amounts are per plan month).
  def month_category_for(month)
    month_categories.find_by(month: month) || month_categories.build(month: month)
  end

  private
    def assign_public_id
      self.public_id ||= SecureRandom.uuid
    end

    # Stamps this record with the plan's next knowledge value so delta
    # requests on the categories list return it (including tombstones)
    # for later last_knowledge_of_server values.
    def assign_knowledge
      self.knowledge = budget.next_knowledge!
      knowledge_will_change!
    end
end
