# #411 / #56 CAT-07. Keep reorder separate from moving categories between
# groups. The positions are presentation metadata, not money or Undo records.
class PlanOrder
  DIRECTIONS = { "up" => -1, "down" => 1 }.freeze

  # Preserve the caller's eligibility filters and special options. Only the
  # ordinary category order is shared by the plan pickers and the plan export.
  def self.categories(scope)
    scope.joins(:category_group).order("category_groups.position, category_groups.id, categories.position, categories.id")
  end

  def self.move(budget, kind:, source:, direction:, before:)
    return false unless source.is_a?(String)
    return false unless (DIRECTIONS.key?(direction) && before.blank?) || (direction.blank? && before.is_a?(String) && before.present?)

    budget.with_lock do
      groups = budget.category_groups.not_deleted.where(internal: false)
      editable = groups.editable_in_plan.where(hidden: false)
      case kind
      when "group"
        reorder(groups.order(:position, :id).to_a, editable.ids.to_set, source, direction, before)
      when "category"
        category = budget.categories.not_deleted.where(hidden: false, internal: false, payment_account_id: nil).find_by(public_id: source)
        next false unless category && editable.exists?(id: category.category_group_id)

        siblings = budget.categories.not_deleted.where(category_group_id: category.category_group_id, internal: false).order(:position, :id).to_a
        movable = siblings.reject { |row| row.hidden? || row.payment? }.map(&:id).to_set
        reorder(siblings, movable, source, direction, before)
      else
        false
      end
    end
  end

  def self.reorder(rows, movable, source, direction, before)
    eligible = rows.select { |row| movable.include?(row.id) }
    origin = eligible.index { |row| row.public_id == source }
    return false unless origin

    order = eligible.dup
    if direction.present?
      destination = origin + DIRECTIONS.fetch(direction)
      return false unless destination.between?(0, order.size - 1)
      order[origin], order[destination] = order[destination], order[origin]
    else
      moving = order.delete_at(origin)
      destination = order.index { |row| row.public_id == before }
      return false unless destination
      order.insert(destination, moving)
    end
    return false if order == eligible

    # Open slots belong to movable siblings only. Keep protected rows in
    # their relative slots, including hidden rows that appear in exports.
    replacements = order.each
    desired = rows.map { |row| movable.include?(row.id) ? replacements.next : row }
    positions = rows.map(&:position)
    unless positions.none?(&:nil?) && positions.uniq.size == positions.size
      positions = untied_positions(desired, movable)
      return false unless positions
    end
    desired.zip(positions).each do |row, position|
      row.update_columns(position: position) unless row.position == position
    end
    true
  end

  # Legacy ties sort by id. Resolve a tie using only positions between fixed
  # rows; refuse if a damaged list has no slots, rather than touching a
  # protected row or writing a partial order.
  def self.untied_positions(rows, movable)
    positions = rows.map(&:position)
    fixed = rows.each_index.reject { |index| movable.include?(rows[index].id) }
    return if fixed.any? { |index| positions[index].nil? }

    ([ -1 ] + fixed + [ rows.size ]).each_cons(2) do |left, right|
      count = right - left - 1
      next if count.zero?

      # Positions use the schema's signed 32-bit integer range.
      minimum = left.negative? ? -(2**31) : positions[left] + 1
      maximum = right == rows.size ? (2**31) - 1 : positions[right] - 1
      return if maximum - minimum + 1 < count

      starting_position = (positions[(left + 1)...right].compact.min || 1).clamp(minimum, maximum - count + 1)
      positions[(left + 1)...right] = (starting_position...(starting_position + count)).to_a
    end
    positions
  end
  private_class_method :reorder, :untied_positions
end
