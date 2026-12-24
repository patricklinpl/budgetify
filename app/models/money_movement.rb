require "securerandom"

class MoneyMovement < ApplicationRecord
  belongs_to :budget
  belongs_to :money_movement_group, optional: true
  belongs_to :performed_by_user, class_name: "User", optional: true
  belongs_to :from_category, class_name: "Category", optional: true
  belongs_to :to_category, class_name: "Category", optional: true

  scope :not_deleted, -> { where(deleted: false) }

  # assignments/recent_moves/tab_moved.json includes removals from deleted
  # categories. Use the source's current deletion flag for that distinction.
  def self.of_kind(kind)
    return all if kind == "all"

    deleted_sources = Category.where(deleted: true).select(:id)
    if kind == "moved"
      where.not(from_category_id: nil)
        .where.not(to_category_id: nil).or(where(from_category_id: deleted_sources))
    else
      where(from_category_id: nil).where.not(to_category_id: nil)
        .or(where(to_category_id: nil).where.not(from_category_id: deleted_sources))
    end
  end

  before_validation :assign_public_id, on: :create
  before_save :stamp_knowledge

  validates :month, :amount, presence: true

  private
    def assign_public_id
      self.public_id ||= SecureRandom.uuid
    end

    # Stamps this record with the plan's next knowledge value so delta
    # requests on the money movements list return it (spec:
    # last_knowledge_of_server).
    def stamp_knowledge
      self.knowledge = budget.next_knowledge!
      knowledge_will_change!
    end
end
