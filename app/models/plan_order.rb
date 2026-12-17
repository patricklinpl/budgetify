# The one place that changes the order of the plan's groups and categories,
# and moves a category to another group (#411).
#
# [reference] fixtures/undocumented/categories/: a drag changes a row's place
# and nothing else; a category moved to another group takes its assigned,
# activity and available with it; Undo of a move to another group puts it back
# at its old place, while a reorder leaves Undo disabled.
#
# [engineering] `before` is the row the moved row is placed in front of, or nil
# for the end of the group (or of the plan, for a group). The recording's drag
# placed a row one above the drop target when moving down and ignored a drop on
# the next row; the recording marks that [unverified] and it looks like a quirk
# of that drag, so a row lands where the marker shows.
#
# Everything runs in one write transaction (Rails opens it with BEGIN
# IMMEDIATE, so the rows read here cannot change under the write) and reads
# the rows again past the request's query cache, as MonthAssignment does.
# Positions 1..n are written to the group's live rows, hidden ones included,
# in the order shown (position, id: old data holds equal or empty positions).
# Only rows whose position (or group) changed are saved, through the model, so
# each gets its new knowledge value. A move changes no amount.
class PlanOrder
  class Refused < StandardError; end

  NAME_TAKEN = "A category with this name already exists in this group".freeze
  GONE = "The category or the group was deleted or changed, so nothing was moved.".freeze

  # `history:` records one Undo step when the category changed group
  # (kind move_category). A reorder, or a move to where the row already is,
  # records nothing. Returns a Hash: changed (anything written), moved (the
  # category changed group), before and after (the group and position of every
  # row written, for the step).
  def self.move_category!(category, group:, before: nil, history: nil)
    Category.transaction do
      Category.uncached do
        new(category.budget_id).move_category(category, group, before, history)
      end
    end
  end

  def self.move_group!(group, before: nil)
    CategoryGroup.transaction do
      CategoryGroup.uncached do
        new(group.budget_id).move_group(group, before)
      end
    end
  end

  def initialize(budget_id)
    @budget_id = budget_id
  end

  def move_category(category, group, before, history)
    moving = Category.find_by(id: category.id)
    target = CategoryGroup.find_by(id: group.id)
    anchor = Category.find_by(id: before.id) if before
    raise Refused, GONE unless live_category?(moving) && live_group?(target)
    raise Refused, GONE if before && !live_category?(anchor)
    raise Refused, "The place you chose is no longer in that group, so nothing was moved." if anchor && anchor.category_group_id != target.id

    source = moving.category_group
    changing_group = source.id != target.id
    if changing_group
      raise Refused, "A card payment category stays in its own group, so nothing was moved." if moving.payment?
      raise Refused, "Categories cannot be moved into #{target.name}, so nothing was moved." unless target.category_creation_allowed?
      raise Refused, NAME_TAKEN if NameCheck.category_taken?(target, moving.name)
    end

    old_rows = ordered(source.categories)
    new_rows = changing_group ? ordered(target.categories) : old_rows.dup
    new_rows.delete(moving)
    new_rows.insert(insertion_index(new_rows, old_rows, moving, anchor), moving)
    return { changed: false, moved: false, before: {}, after: {} } if !changing_group && new_rows.map(&:id) == old_rows.map(&:id)

    index_before = old_rows.index(moving)
    follower_before = old_rows[index_before + 1]
    images_before = {}
    images_after = {}
    renumber(new_rows, target, images_before, images_after)
    renumber(old_rows - [ moving ], source, images_before, images_after) if changing_group
    result = { changed: images_after.any?, moved: changing_group, before: images_before, after: images_after }
    if changing_group && history
      new_index = new_rows.index(moving)
      history.record!(kind: "move_category",
        before: { "order" => image(moving, source, index_before, follower_before, images_before) },
        after: { "order" => image(moving, target, new_index, new_rows[new_index + 1], images_after) })
    end
    result
  end

  def move_group(group, before)
    moving = CategoryGroup.find_by(id: group.id)
    anchor = CategoryGroup.find_by(id: before.id) if before
    raise Refused, GONE unless live_group?(moving)
    raise Refused, GONE if before && !live_group?(anchor)

    old_rows = ordered(CategoryGroup.where(budget_id: @budget_id).where(internal: false))
    new_rows = old_rows.dup
    new_rows.delete(moving)
    new_rows.insert(insertion_index(new_rows, old_rows, moving, anchor), moving)
    return { changed: false, moved: false, before: {}, after: {} } if new_rows.map(&:id) == old_rows.map(&:id)

    images_before = {}
    images_after = {}
    renumber_groups(new_rows, images_before, images_after)
    { changed: images_after.any?, moved: false, before: images_before, after: images_after }
  end

  # Writes the Undo step's image back: the category goes to the group the
  # image names, in front of the row that followed it, else at the same place
  # number, else at the end. Refused unless the category is live and still in
  # `from_group_id`, and the destination group is live. Reordering records
  # nothing, so exact positions are never relied on (#411).
  def self.restore!(budget, image:, from_group_id:)
    Category.transaction do
      Category.uncached do
        category = Category.find_by(id: image["category"])
        group = CategoryGroup.find_by(id: image["group"])
        stale = category.nil? || category.budget_id != budget.id || category.deleted || category.category_group_id != from_group_id
        stale ||= group.nil? || group.budget_id != budget.id || group.deleted || group.internal
        raise Refused, "Nothing was changed: the category was moved or deleted after that step, so it cannot be applied safely." if stale

        rows = group.categories.not_deleted.where.not(id: category.id).to_a.sort_by { |row| [ row.position || -Float::INFINITY, row.id ] }
        follower = rows.find { |row| row.id == image["next"] }
        follower ||= rows[image["index"]] if image["index"] < rows.size
        move_category!(category, group: group, before: follower)
      end
    end
  end

  private
    def live_category?(row) = row && row.budget_id == @budget_id && !row.deleted && !row.internal
    def live_group?(row) = row && row.budget_id == @budget_id && !row.deleted && !row.internal

    # Where the moved row goes among the others (it is already out of
    # `others`): in front of the anchor, at its own place when the anchor is
    # the row itself, at the end without an anchor.
    def insertion_index(others, old_rows, moving, anchor)
      return others.size if anchor.nil?
      return old_rows.index(moving) if anchor.id == moving.id

      others.index(anchor)
    end

    # position, id with empty positions first, as the scope orders them.
    def ordered(relation)
      relation.where(deleted: false).to_a.sort_by { |row| [ row.position || -Float::INFINITY, row.id ] }
    end

    def renumber(rows, group, images_before, images_after)
      rows.each_with_index do |row, index|
        position = index + 1
        next if row.position == position && row.category_group_id == group.id

        images_before[row.id.to_s] = { "group" => row.category_group_id, "position" => row.position }
        row.update!(category_group_id: group.id, position: position)
        images_after[row.id.to_s] = { "group" => group.id, "position" => position }
      end
    end

    def renumber_groups(rows, images_before, images_after)
      rows.each_with_index do |row, index|
        position = index + 1
        next if row.position == position

        images_before[row.id.to_s] = { "position" => row.position }
        row.update!(position: position)
        images_after[row.id.to_s] = { "position" => position }
      end
    end

    # What the Undo step keeps of one side: where the category was (group,
    # place number, the row after it) and every row the move changed.
    def image(category, group, index, follower, rows)
      { "category" => category.id, "group" => group.id, "index" => index, "next" => follower&.id, "rows" => rows }
    end
end
