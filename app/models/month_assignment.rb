# Sets a category's Assigned amount for a plan month and records the money
# movement between Ready to Assign and the category (shared by the API and the
# budget grid so both write the same rows).
class MonthAssignment
  # [engineering] The lookup, the save and the movement are one transaction.
  # Rails' SQLite adapter opens it with BEGIN IMMEDIATE, which takes the write
  # lock first, so the row read here cannot be outdated by a request on
  # another connection: the second assignment waits, finds the first one's
  # row, and moves the difference from the amount that one stored (last write
  # wins). The read skips the request's query cache, which may hold the row
  # from an earlier lookup. A deleted category or a failed validation writes nothing, so it returns
  # the row with its errors without rolling back a caller's transaction.
  def self.set!(budget:, category:, month:, amount:, user:)
    MonthCategory.transaction do
      MonthCategory.uncached do
        # [engineering] A category deleted meanwhile (another request, a group
        # deletion) must not get a new month row: check it again here, inside
        # the write transaction and past the query cache.
        if Category.where(id: category.id, deleted: true).exists?
          month_category = category.month_category_for(month)
          month_category.errors.add(:base, "The category was deleted")
          next month_category
        end

        month_category = category.month_category_for(month)
        previous = month_category.budgeted.to_i
        month_category.budgeted = amount
        next month_category unless month_category.save

        delta = month_category.budgeted.to_i - previous
        record_movement(budget, category, month, delta, user)
        month_category
      end
    end
  end

  def self.record_movement(budget, category, month, delta, user)
    return if delta.zero?

    group = budget.money_movement_groups.create!(group_created_at: Time.current, month: month, performed_by_user: user)
    budget.money_movements.create!(
      money_movement_group: group, month: month, moved_at: Time.current, performed_by_user: user,
      from_category: delta.negative? ? category : nil, to_category: delta.negative? ? nil : category, amount: delta.abs
    )
  end
end
