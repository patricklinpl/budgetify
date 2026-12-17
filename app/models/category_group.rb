require "securerandom"

class CategoryGroup < ApplicationRecord
  MAX_NAME_LENGTH = 50

  belongs_to :budget
  has_many :categories, dependent: :destroy

  scope :not_deleted, -> { where(deleted: false) }
  # The order a person sees: position, then id (#411 [engineering]).
  scope :in_plan_order, -> { order("category_groups.position", "category_groups.id") }

  # CAT-05 [engineering]: the web lifecycle controls must not rename, hide,
  # or delete groups maintained by the card-account lifecycle.
  scope :editable_in_plan, -> {
    not_deleted.where(internal: false).where.not(name: Budget::CREDIT_CARD_PAYMENTS_GROUP_NAME)
      .where.not(id: Category.not_deleted.where.not(payment_account_id: nil).select(:category_group_id))
  }

  before_validation :assign_public_id, on: :create
  # #56 CAT-01: the plan grid's Add Category (+) is offered on ordinary groups
  # only. Credit Card Payments is system-managed: one payment category per
  # credit account, each paired to its card (YNAB docs: Credit Card Payments
  # guide), so a manually created, unpaired category has no place there. The
  # reference fixture does not capture the affordance on that group; this is
  # [engineering] from the paired-payment invariant.
  def category_creation_allowed?
    name != Budget::CREDIT_CARD_PAYMENTS_GROUP_NAME
  end

  # Groups made outside the plan toolbar (Fresh Start, card payment groups,
  # the API) append in creation order; the toolbar places its group at the
  # top of the plan itself [reference].
  before_validation on: :create do
    self.position ||= (budget.category_groups.maximum(:position) || 0) + 1 if budget
  end
  before_save :assign_knowledge

  validates :name, presence: true, length: { maximum: MAX_NAME_LENGTH }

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
