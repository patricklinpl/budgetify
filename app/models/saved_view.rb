require "securerandom"

# #59 VIEW-01: a saved, named set of categories that narrows the plan grid.
# [engineering] The reference audit pinned only that a view keeps its category
# predicate; the name rules (1 to 50 characters, unique within the plan ignoring
# case) and the at-least-one-category rule are this app's choices. A view is
# presentation only: it never writes to a category, an amount or an assignment.
class SavedView < ApplicationRecord
  MAX_NAME_LENGTH = 50
  NAME_TAKEN = "is already used by another view".freeze

  # The built-in views YNAB lists in Manage Views (All and Overspent are not in it).
  # [engineering] They are fixed rows here, kept only so their position can be saved.
  BUILT_INS = { "underfunded" => "Underfunded", "overfunded" => "Overfunded", "money_available" => "Money Available", "snoozed" => "Snoozed" }.freeze

  belongs_to :budget
  has_many :saved_view_categories, dependent: :destroy
  has_many :categories, through: :saved_view_categories

  before_validation :assign_public_id, on: :create
  before_validation { self.name = name.to_s.strip }

  validates :name, presence: true, length: { maximum: MAX_NAME_LENGTH }
  validate :name_unique_in_plan

  # The categories of this plan a view can hold: the ones the grid lists.
  def self.selectable_categories(budget)
    budget.categories.not_deleted.where(internal: false)
      .joins(:category_group).merge(CategoryGroup.where(deleted: false, internal: false))
  end

  # Manage Views rows in the plan's saved order: [key, label, saved_view or nil].
  # A key is a built-in slug or a custom view's public id. Keys that no longer
  # exist are dropped; new ones go last (built-ins first by default, then custom
  # views oldest first), so a plan that was never reordered shows the default.
  def self.ordered_rows(budget, views = budget.saved_views.to_a)
    by_key = BUILT_INS.map { |key, label| [ key, [ key, label, nil ] ] }.to_h
    views.each { |view| by_key[view.public_id] = [ view.public_id, view.name, view ] }
    saved = Array(budget.view_order).map(&:to_s).select { |key| by_key.key?(key) }.uniq
    (saved + (by_key.keys - saved)).map { |key| by_key.fetch(key) }
  end

  # Moves one row up or down by one place and saves the whole order. An unknown
  # key or direction changes nothing. Returns true when the order was written.
  def self.move(budget, key:, direction:)
    keys = ordered_rows(budget).map(&:first)
    index = keys.index(key.to_s)
    delta = { "up" => -1, "down" => 1 }[direction.to_s]
    return false if index.nil? || delta.nil?

    target = index + delta
    return false unless target.between?(0, keys.size - 1)

    keys[index], keys[target] = keys[target], keys[index]
    budget.update!(view_order: keys)
    true
  end

  # Creates the view and its category links together, or nothing. Returns the
  # view; check #persisted? and #errors.
  def self.create_for(budget, name:, category_public_ids:)
    view = budget.saved_views.new(name: name)
    ids = Array(category_public_ids).map(&:to_s).reject(&:blank?).uniq
    found = selectable_categories(budget).where(public_id: ids).to_a
    if ids.empty?
      view.errors.add(:base, "Choose at least one category.")
    elsif found.size != ids.size
      view.errors.add(:base, "Choose categories from this plan.")
    end
    begin
      transaction do
        if view.errors.empty? && view.save
          found.each { |category| view.saved_view_categories.create!(category: category) }
        else
          view.valid? if view.errors.empty?
          raise ActiveRecord::Rollback
        end
      end
    rescue ActiveRecord::RecordNotUnique
      # Two requests with the same name at once: the unique index wins, and the
      # loser gets the normal validation error instead of a 500.
      view.errors.add(:name, NAME_TAKEN)
    end
    view
  end

  # Renames the view and replaces its categories together, or changes nothing.
  # Same name and category rules as create_for. Returns self; check #errors.
  def update_for(name:, category_public_ids:)
    ids = Array(category_public_ids).map(&:to_s).reject(&:blank?).uniq
    found = self.class.selectable_categories(budget).where(public_id: ids).to_a
    self.name = name
    if ids.empty?
      errors.add(:base, "Choose at least one category.")
    elsif found.size != ids.size
      errors.add(:base, "Choose categories from this plan.")
    end
    begin
      self.class.transaction do
        if errors.empty? && save
          saved_view_categories.where.not(category_id: found.map(&:id)).destroy_all
          (found.map(&:id) - saved_view_categories.pluck(:category_id)).each { |id| saved_view_categories.create!(category_id: id) }
        else
          valid? if errors.empty?
          raise ActiveRecord::Rollback
        end
      end
    rescue ActiveRecord::RecordNotUnique
      errors.add(:name, NAME_TAKEN)
    end
    self
  end

  private
    def assign_public_id
      self.public_id ||= SecureRandom.uuid
    end

    def name_unique_in_plan
      return if name.blank? || budget.nil?
      return unless new_record? || name_changed?

      clash = budget.saved_views.where("name_key(name) = ?", NameCheck.key(name)).where.not(id: id)
      errors.add(:name, NAME_TAKEN) if clash.exists?
    end
end
