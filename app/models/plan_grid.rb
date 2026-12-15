# Budget grid rows for a plan month (issue #56): each category with its
# assigned, activity and available amounts, the same figures as the API.
class PlanGrid
  def self.build(budget, show_hidden: false, month: Date.current.beginning_of_month)
    groups = budget.category_groups.not_deleted.where(internal: false).order(:id)
    groups = groups.where(hidden: false) unless show_hidden
    rows = groups.map do |group|
      categories = group.categories.not_deleted.where(internal: false).order(:id)
      categories = categories.where(hidden: false) unless show_hidden
      lines = categories.map do |category|
        data = CategorySerializer.as_json(category, month: month)
        { category: category, assigned: data[:budgeted], activity: data[:activity], available: data[:balance] }
      end
      { group: group, rows: lines,
        assigned: lines.sum { |r| r[:assigned] }, activity: lines.sum { |r| r[:activity] }, available: lines.sum { |r| r[:available] } }
    end
    [ rows, budget.categories.not_deleted.where(internal: false, hidden: true).count ]
  end

  # #59 VIEW-FILTER-01: Overspent and Money Available use the sign of Available.
  # #58 TARGET-02 [reference]: Snoozed shows the categories snoozed in this month.
  # Underfunded uses the app’s supported target, overspend and card needs.
  # Scheduled-only needs and the Overfunded view remain unbuilt.
  # [engineering] Groups with no matching row are dropped, and a shown group's
  # totals are summed over the rows that are shown. Nothing is written.
  FILTER_LABELS = {
    "overspent" => "Overspent", "money_available" => "Money Available", "underfunded" => "Underfunded", "snoozed" => "Snoozed"
  }.freeze

  # #59 VIEW-01: keep only the categories a saved view holds. Same shape and the
  # same group-total rule as .filter: groups with no kept row are dropped and a
  # shown group's totals are summed over the rows that are shown. Nothing is written.
  def self.restrict_to(rows, category_ids)
    allowed = category_ids.to_set
    hidden = 0
    kept = rows.filter_map do |entry|
      lines = entry[:rows].select { |line| allowed.include?(line[:category].id) }
      hidden += entry[:rows].size - lines.size
      next if lines.empty?
      entry.merge(rows: lines, assigned: lines.sum { |r| r[:assigned] },
        activity: lines.sum { |r| r[:activity] }, available: lines.sum { |r| r[:available] })
    end
    [ kept, hidden ]
  end

  def self.filter(rows, key, month:)
    return restrict_to(rows, AutoAssign.underfunded_category_ids(rows, month: month)) if key == "underfunded"

    snoozed_ids = if key == "snoozed"
      ids = rows.flat_map { |entry| entry[:rows].filter_map { |line| line[:category].id if MonthlyTarget.any?(line[:category]) } }
      MonthCategory.where(category_id: ids, month: month.beginning_of_month, snoozed: true).pluck(:category_id).to_set
    end
    kept = rows.flat_map do |entry|
      entry[:rows].filter_map do |line|
        matches = case key
        when "overspent" then line[:available].negative?
        when "money_available" then line[:available].positive?
        when "snoozed" then snoozed_ids.include?(line[:category].id)
        end
        line[:category].id if matches
      end
    end
    restrict_to(rows, kept)
  end
end
