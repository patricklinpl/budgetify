require "securerandom"

class Payee < ApplicationRecord
  MAX_NAME_LENGTH = 500

  belongs_to :budget
  belongs_to :transfer_account, class_name: "Account", optional: true, inverse_of: :transfer_payee
  has_many :payee_locations, dependent: :destroy
  has_many :rename_rules, -> { order(:id) }, class_name: "PayeeRenameRule", dependent: :destroy

  scope :not_deleted, -> { where(deleted: false) }

  # The payees whose name is +text+ by NameCheck.key (#459). [engineering]
  # Accents count ("Cafe" is not "Café"), case does not, and the case folding
  # makes "Straße" and "Strasse" one name. Duplicates from before #459 can
  # match together: the exact spelling comes first, then the lowest id, so
  # `.first` is the same payee for every caller.
  # The typed text goes in as bound values, never into the SQL string: a NUL
  # character ends a quoted literal early in SQLite.
  scope :named, ->(text) {
    key = NameCheck.key(text)
    next none if key.empty?

    bound = ->(name, value) { Arel::Nodes::BindParam.new(ActiveRecord::Relation::QueryAttribute.new(name, value, ActiveModel::Type::String.new)) }
    exact = Arel::Nodes::Case.new.when(arel_table[:name].eq(bound.call("name", text.to_s))).then(0).else(1)
    where(Arel::Nodes::NamedFunction.new("name_key", [ arel_table[:name] ]).eq(bound.call("name_key", key)))
      .order(exact, :id)
  }

  # The payee called +text+ in this relation (see `named`), else a new one.
  # Callers keep their own handling of RecordInvalid.
  def self.find_or_create_named!(text)
    named(text).first || create!(name: text)
  end

  # Payees an Undo restores together with this one. They had their names
  # side by side before, so they do not count as a clash.
  attr_accessor :restored_with

  before_validation :assign_public_id, on: :create
  before_save :assign_knowledge

  validates :name, presence: true, length: { maximum: MAX_NAME_LENGTH }
  validate :name_is_unique_within_plan, unless: :transfer_payee?, if: :name_check_due?

  # Transfer payees are auto-created per account and managed through the
  # account; the API treats them as read-only (spec: renaming one is a 400).
  def transfer_payee?
    transfer_account_id.present?
  end

  private
    def assign_public_id
      self.public_id ||= SecureRandom.uuid
    end

    def assign_knowledge
      self.knowledge = budget.next_knowledge!
      knowledge_will_change!
    end

    # A plan can hold duplicates from before #459; saving another field of
    # one is fine. An Undo that brings a payee back is checked again.
    def name_check_due?
      new_record? || name_changed? || (deleted_changed? && !deleted)
    end

    # Duplicate payee names within a plan are rejected (case-insensitive);
    # soft-deleted payees do not block reuse.
    def name_is_unique_within_plan
      return if name.blank?

      clash = budget.payees.not_deleted.where.not(id: [ id, *restored_with ]).named(name)
      errors.add(:name, "has already been taken") if clash.exists?
    end
end
