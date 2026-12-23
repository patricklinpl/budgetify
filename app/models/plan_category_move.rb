require "digest"

# #411 CAT-07: change a category's group and position, not its identity or
# any ledger row. Its usual category save stamps the v1 membership delta.
class PlanCategoryMove
  class Invalid < StandardError; end

  STALE = "Nothing was changed: the category or group order has changed.".freeze
  MAX_POSITION = (2**31) - 1

  def self.groups(budget)
    budget.category_groups.editable_in_plan.where(hidden: false).order(:position, :id)
  end

  def self.categories(budget)
    budget.categories.not_deleted.where(hidden: false, internal: false, payment_account_id: nil, category_group_id: groups(budget).select(:id))
  end

  def self.move!(budget, source:, source_group:, destination:, history:, placement: nil)
    raise Invalid, STALE unless [ nil, "", "top" ].include?(placement)
    raise Invalid, STALE unless [ source, source_group, destination ].all? { |value| value.is_a?(String) && value.present? }

    budget.with_lock do
      category = categories(budget).find_by(public_id: source)
      origin = groups(budget).find_by(public_id: source_group)
      target = groups(budget).find_by(public_id: destination)
      raise Invalid, STALE unless category && origin && target && origin.id == category.category_group_id && target != origin

      if [ origin, target ].any? { |group| NameCheck.taken?(group.categories.where.not(id: category.id), category.name) }
        raise Invalid, "A category with this name already exists in one of those groups."
      end

      siblings = target.categories.not_deleted
      position = if placement == "top"
        siblings.minimum(:position).to_i - 1
      else
        siblings.maximum(:position).to_i + 1
      end
      raise Invalid, "The destination group has no available position." unless position.between?(-MAX_POSITION - 1, MAX_POSITION)

      neighbors = sibling_fingerprint(budget, category, [ origin.id, target.id ])
      before = image(category, neighbors)
      category.update!(category_group: target, position: position)
      history.record!(kind: :category_group_move, before: before, after: image(category, neighbors))
      category
    end
  end

  # Move and replay both use the same ordinary group scope. Compare only
  # ordering/membership metadata: a later assignment or purchase is not
  # rewritten, and need not invalidate this structural Undo.
  def self.replay!(budget, from:, to:)
    category = categories(budget).find_by(id: from.fetch("id"))
    target = groups(budget).find_by(id: to.fetch("group"))
    raise UndoHistory::Refused, STALE unless category && target

    neighbors = sibling_fingerprint(budget, category, [ from.fetch("group"), target.id ])
    raise UndoHistory::Refused, STALE unless image(category, neighbors) == from

    category.update!(category_group: target, position: to.fetch("position"))
  end

  def self.image(category, neighbors)
    { "id" => category.id, "group" => category.category_group_id, "position" => category.position,
      "name" => category.name, "neighbors" => neighbors }
  end

  def self.sibling_fingerprint(budget, category, group_ids)
    rows = budget.categories.not_deleted.where(category_group_id: group_ids).where.not(id: category.id)
      .order(:id).pluck(:id, :category_group_id, :position, :name, :hidden, :internal, :payment_account_id)
    Digest::SHA256.hexdigest(JSON.generate(rows))
  end

  private_class_method :image, :sibling_fingerprint
end
