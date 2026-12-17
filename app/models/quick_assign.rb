# The quick buttons for ONE category in the month being viewed (issue #409):
# Underfunded, Assigned Last Month, Spent Last Month, Average Assigned, Average
# Spent, Reset Available Amount and Reset Assigned Amount.
#
# [reference] fixtures/undocumented/assignments/quick_assign/*.json: in January
# Groceries held Assigned 0, Activity 0, Available 60 (December: assigned 100,
# spent 40), Ready to Assign 900. Assigned Last Month and Average Assigned set
# Assigned to 100 (Ready to Assign 800); Spent Last Month and Average Spent set
# it to 40 (860); Reset Available Amount sets it to -60 (960); Reset Assigned
# Amount from 25 sets it to 0; Underfunded on a monthly 200 target with nothing
# assigned adds 200 (Ready to Assign 1,000 -> 800).
#
# Nothing here computes a figure a second way: the category's figures come from
# CategorySerializer, the averages from AutoAssignHistory, the need from
# MonthlyTarget.auto_need and the Ready to Assign from ReadyToAssign. The write
# is MoneyMove.assign! (one transaction, one money movement, one Undo step).
#
# [engineering] Last month and the averages SET Assigned; they do not add.
# "Last month" is the month before the viewed one. Spent is minus the activity,
# so a month with more refunds than spending is negative and its button is not
# offered [unverified]. Underfunded ADDS what is missing: the larger of the
# overspend and the target's need, as the whole-plan version does [inferred],
# at most the month's Ready to Assign, and its label says so when cut short.
# [engineering] A button that would change nothing is disabled and, if it is
# submitted anyway, writes nothing and records no Undo step.
# [engineering] For a month that has not begun, Underfunded leaves out a Refill
# or repeating-by-date target: MonthlyTarget.funded returns 0 for a future
# month, so their need would not fall after money is assigned and a second
# click would add it again. An overspent category is still offered its overspend
# there, and target_left_out says that the target is not in the amount.
# Overspent and monthly, weekly, one-time dated and debt targets are right for
# next month.
# [engineering] [unverified] The averages are rounded to a whole cent (ties to
# even), like a typed amount (AssignedExpression): an average can be a fraction
# of a cent, and here it is written, not only shown.
class QuickAssign
  Refused = MoneyMove::Refused
  STALE = "Nothing was changed: the amounts changed after this page was opened. Review them and try again.".freeze
  KEYS = %w[underfunded assigned_last_month spent_last_month average_assigned average_spent reset_available reset_assigned].freeze

  # amount: the figure on the button (the Assigned it sets, or for Underfunded
  # the amount it adds). assigned: the Assigned that results. needed: for
  # Underfunded, the full need; partial is true when Ready to Assign cut it.
  Option = Struct.new(:key, :label, :amount, :assigned, :disabled, :partial, :needed, :target_left_out, keyword_init: true)
  Overview = Struct.new(:assigned, :activity, :available, :ready, keyword_init: true)
  Applied = Struct.new(:option, :changed, keyword_init: true)

  # The same categories the Assigned editor is offered for, hidden included.
  def self.scope(budget) = budget.categories.not_deleted.where(internal: false, payment_account_id: nil)

  def self.overview(budget, category, month)
    data = CategorySerializer.as_json(category, month: month)
    Overview.new(assigned: data[:budgeted].to_i, activity: data[:activity].to_i, available: data[:balance].to_i,
      ready: ReadyToAssign.for(budget, month).total)
  end

  def self.options(budget, category, month)
    now = overview(budget, category, month)
    last = CategorySerializer.as_json(category, month: month.prev_month)
    averages = AutoAssignHistory.averages([ category ], month: month).transform_values { |amount| amount.round(-1, half: :even) }
    list = []
    list << underfunded(category, month, now)
    list << set("assigned_last_month", "Assigned Last Month", last[:budgeted].to_i, now)
    list << set("spent_last_month", "Spent Last Month", -last[:activity].to_i, now) unless last[:activity].to_i.positive?
    list << set("average_assigned", "Average Assigned", averages[:assigned], now)
    list << set("average_spent", "Average Spent", averages[:spent], now) unless averages[:spent].negative?
    list << set("reset_available", "Reset Available Amount", now.assigned - now.available, now)
    list << set("reset_assigned", "Reset Assigned Amount", 0, now)
    list.compact
  end

  # The one option's key from the form, applied. `expected` is the resulting
  # Assigned the page showed. Everything is read again inside the write
  # transaction, past the query cache; any difference refuses and writes nothing.
  def self.apply!(budget:, category:, month:, key:, expected:, user:, history: nil)
    MoneyMove.write_transaction do
      fresh = scope(budget).find_by(id: category.id)
      option = options(budget, fresh, month).find { |o| o.key == key.to_s } if fresh
      raise Refused, STALE if option.nil? || expected != option.assigned
      next Applied.new(option: option, changed: false) if option.disabled

      saved = MoneyMove.assign!(budget: budget, category: fresh, month: month, amount: option.assigned, user: user, history: history)
      raise Refused, "#{saved.errors.full_messages.to_sentence}." if saved.errors.any?

      Applied.new(option: option, changed: true)
    end
  end

  def self.set(key, label, amount, now)
    Option.new(key: key, label: label, amount: amount, assigned: amount, disabled: amount == now.assigned, partial: false)
  end
  private_class_method :set

  def self.underfunded(category, month, now)
    left_out = month > Date.current.beginning_of_month && (MonthlyTarget.refill?(category) || MonthlyTarget.repeating_dated?(category))
    need = [ -now.available, left_out ? 0 : MonthlyTarget.auto_need(category, month) ].max
    return unless need.positive?

    give = [ need, [ now.ready, 0 ].max ].min
    Option.new(key: "underfunded", label: "Underfunded", amount: give, assigned: now.assigned + give, disabled: give.zero?, partial: give < need,
      needed: need, target_left_out: left_out)
  end
  private_class_method :underfunded
end
