# Numbers for the plan header pill and the Summary panel (issue #56 plan
# header). [reference] The reference Summary lists Left Over from Last Month,
# Assigned, Activity and Available, and the header shows Ready to Assign.
# [engineering] Assigned, Activity and Available are the sums of every category
# row in the grid, hidden categories included (the caller passes the grid built
# with show_hidden: true, so neither a chip filter nor the hidden toggle changes
# them), and Left Over is the remainder, so the four always add up. With an
# active custom view (`view_category_ids`) those four and Underfunded are summed
# over the view's categories only; see build. Ready to Assign is the same
# figure the API reports for the month and never changes with a view.
#
# Cost to Be Me (this file's `targets`): [reference] the reference panel lists
# the month's targets total under that heading. [engineering] Only the one
# built target kind counts (a monthly set-aside amount, see MonthlyTarget), over
# every non-deleted category including hidden ones; other target kinds are not
# built so they add nothing. Nothing is written.
#
# Auto-Assign rows: [reference] the reference panel lists Assigned Last Month and
# Assigned in Future Months among its rows. [engineering] Assigned Last Month is
# the sum of the previous month's assigned amounts over the categories that are
# not hidden (a category in a hidden group is hidden too). [reference] YNAB's
# Auto-Assign help page says that with no category selected its options leave
# out hidden categories; that page is the source, the reference panel was not
# observed with hidden categories. Assigned in Future Months is the sum of the
# assigned amounts of every month after the viewed month, over every category
# (not covered by that page, so left as it was).
#
# Spent Last Month: [reference] observed in the reference with synthetic data:
# an October with $25 of grocery spending showed Spent Last Month $25.00 in
# November, as a positive number. [engineering] It is the previous month's
# Activity (the same figure the grid shows) summed over the same categories as
# Activity, negated, so spending shows as a positive amount, over the categories
# that are not hidden, like Assigned Last Month. Not observed in the reference:
# a month with refunds or other inflows (here they reduce the total and it can
# go negative) and credit card payments (their category's Activity counts like
# any other row, as it does in Activity).
#
# Average Assigned and Average Spent come from AutoAssignHistory, over the same
# non-hidden categories. The other rows stay unbuilt.
class PlanFigures
  # `view_category_ids` (an active custom view) scopes the figures that come from
  # the grid: Assigned, Activity, Available, Left Over and Underfunded.
  # [reference] YNAB: under a custom view Underfunded read $110 against $300 for
  # the whole plan, and Activity and Available changed with the view; the target
  # totals and Ready to Assign did not. The other rows stay whole-plan, unobserved.
  def self.build(budget, grid, month: Date.current.beginning_of_month, view_category_ids: nil)
    scoped = view_category_ids ? PlanGrid.restrict_to(grid, view_category_ids).first : grid
    assigned = scoped.sum { |group| group[:assigned] }
    activity = scoped.sum { |group| group[:activity] }
    available = scoped.sum { |group| group[:available] }
    categories = grid.flat_map { |group| group[:rows].map { |row| row[:category] } }
    ids = categories.map(&:id)
    shown = grid.reject { |group| group[:group].hidden }.flat_map { |group| group[:rows].map { |row| row[:category] } }.reject(&:hidden)
    funding = CreditCardFunding.new(budget)
    ready = ReadyToAssign.for(budget, month)
    averages = AutoAssignHistory.averages(shown, month: month)
    {
      ready_to_assign: ready.total,
      ready_to_assign_lines: ready.lines,
      left_over: available - assigned - activity,
      assigned: assigned,
      activity: activity,
      available: available,
      assigned_last_month: MonthCategory.where(category_id: shown.map(&:id), month: month.prev_month).sum(:budgeted),
      spent_last_month: -shown.sum { |category| CategorySerializer.as_json(category, month: month.prev_month, funding: funding).fetch(:activity) },
      average_assigned: averages[:assigned],
      average_spent: averages[:spent],
      underfunded: AutoAssign.underfunded_total(budget, month: month, grid: scoped),
      assigned_future: MonthCategory.where(category_id: ids).where("month > ?", month).sum(:budgeted),
      # [engineering] Debt Payment Targets (MonthlyTarget.debt?, #66 LOAN-06)
      # count toward the same total: a debt target is a monthly amount too
      # (not separately observed).
      targets: grid.sum { |group| group[:rows].sum { |row| (MonthlyTarget.monthly?(row[:category]) || MonthlyTarget.debt?(row[:category])) ? row[:category].goal_target.to_i : 0 } }
    }
  end
end
