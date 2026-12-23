# The Ready to Assign shown for a month, and the lines that explain it
# (#410, #409).
#
# [reference] fixtures/undocumented/month_rollover/preview/next_month_preassignment.json:
# December with 1,000.00 of inflows, 170.00 assigned and 40.00 of cash
# overspending read 830.00 before and 790.00 after 40.00 was assigned in
# January: "assigned in future" -40.00. January read 790.00 before and 750.00
# after: 830.00 left over, -40.00 cash overspending in December, -40.00
# assigned in January. Lines (inflows, left over, debt inflow, cash
# overspending, assigned) are from leftover_ready_to_assign.json and
# positive_card_balance.json.
#
# The parts come from MonthSerializer::Computation#parts, the same figure the
# v1 API reports as to_be_budgeted. This class only adds the money assigned in
# later months. [engineering] The left-over line is the previous month's total
# BEFORE its own future assignments (830.00 above, not 790.00). The future line
# is the sum of Assigned over every month after the shown one, over every
# non-internal category (hidden and payment categories included), for the
# current and the next month only. It never raises the total: a negative sum (a
# later month reset below zero) is 0, because that money still sits in this
# month's categories [unverified: the recording does not show it].
#
# Months BEFORE the current one have no "Assigned in future" line and nothing
# is subtracted, which is what `main` shows. [engineering] [unverified]: no
# recording shows a past month with later assignments, and subtracting them
# would read -3,000.00 for a healthy plan whose later income paid for them.
class ReadyToAssign
  Line = Struct.new(:label, :amount, keyword_init: true)

  attr_reader :month, :lines, :total

  def self.for(budget, month)
    new(budget, month)
  end

  def initialize(budget, month)
    @month = month
    parts = MonthSerializer::Computation.new(budget, month).parts(month)
    future = month < Date.current.beginning_of_month ? 0 : [ future_assigned(budget, month), 0 ].max
    prev = month.prev_month.strftime("%B")
    @lines = [
      [ "Ready to Assign left over from #{prev}", parts[:leftover] ],
      [ "Inflows to Ready to Assign", parts[:inflows] ],
      [ "Inflow from Debt Account", parts[:debt_inflow] ],
      [ "Cash used by card starting balances", parts[:opening_balance_cash] ],
      [ "Cash overspending in #{prev}", -parts[:cash_overspending] ],
      [ "Assigned in #{month.strftime("%B")}", -parts[:assigned] ],
      [ "Assigned in future", -future ]
    ].reject { |_, amount| amount.zero? }.map { |label, amount| Line.new(label: label, amount: amount) }
    @total = parts[:total] - future
  end

  private
    def future_assigned(budget, month)
      MonthCategory.joins(:category).where(categories: { budget_id: budget.id, internal: false })
        .where("month_categories.month > ?", month).sum(:budgeted)
    end
end
