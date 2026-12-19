# Serializes a Category (spec: Category schema = CategoryBase + currency
# triples). Amounts (budgeted/activity/balance) are integer milliunits for
# the given plan month, with *_currency and *_formatted companions (spec:
# CurrencyFormat). The goal_percentage_complete, goal_months_to_budget,
# goal_under_funded, goal_overall_funded and goal_overall_left fields come from
# MonthlyTarget.api_figures for yearly, custom and have-a-balance targets and
# are null for the other kinds (spec: nullable goal fields).
#
# `funding` is an optional CreditCardFunding for a caller that renders a list
# of categories in one read, so the card rows are loaded once for the list
# instead of once for every payment category. Do not keep one across a write;
# without it each payment category builds its own.
class CategorySerializer
  def self.as_json(category, month: nil, funding: nil)
    month ||= Date.current.beginning_of_month
    # Read the stored rows before month_category_for, which may build an
    # unsaved row for the month on a loaded association.
    stored = stored_rows(category, month)
    month_category = month_category_for(category, month, stored)
    currency_format = category.budget.currency_format
    if category.payment?
      # Credit Card Payment category: activity is derived (funded credit
      # spending in, payments out); stored rows carry only direct
      # assignments. Positive balances carry forward; a red month is cash
      # overspending and resets to zero for the next month (YNAB docs:
      # When Your Credit Card Payment Category is Red).
      funding ||= CreditCardFunding.new(category.budget)
      budgeted_by_month = stored.to_h { |entry| [ entry.month, entry.budgeted.to_i ] }
      months = (budgeted_by_month.keys + funding.active_months(category.payment_account_id, upto: month)).uniq.sort
      balance = 0
      months.each do |entry_month|
        balance += budgeted_by_month.fetch(entry_month, 0) + funding.payment_activity(category.payment_account_id, entry_month)
        balance = 0 if entry_month < month && balance.negative?
      end
      activity = funding.payment_activity(category.payment_account_id, month)
    else
      # The month's available balance carries forward while positive. Any
      # overspent month resets Available to zero for the next month: the
      # cash part of the shortfall is deducted from next month's Ready to
      # Assign, the credit part becomes credit-card payment underfunding
      # (YNAB docs: cash vs credit overspending; spec: Category.balance).
      # A month's own overspend stays visible in that month.
      balance = 0
      stored.each do |entry|
        balance += entry.budgeted.to_i + entry.activity.to_i
        balance = 0 if entry.month < month && balance.negative?
      end
      activity = month_category.activity
    end
    {
      id: category.public_id,
      category_group_id: category.category_group.public_id,
      category_group_name: category.category_group.name,
      name: category.name,
      hidden: category.hidden,
      internal: category.internal,
      original_category_group_id: nil,
      note: category.note,
      goal_type: category.goal_type,
      goal_needs_whole_amount: category.goal_needs_whole_amount,
      goal_day: category.goal_day,
      goal_cadence: category.goal_cadence,
      goal_cadence_frequency: category.goal_cadence_frequency,
      goal_creation_month: category.goal_creation_month&.iso8601,
      goal_target: category.goal_target,
      goal_target_month: nil,
      goal_target_date: category.goal_target_date&.iso8601,
      **MonthlyTarget.api_figures(category, month),
      deleted: category.deleted
    }.merge!(
      Milliunits.fields(:budgeted, month_category.budgeted, currency_format),
      Milliunits.fields(:activity, activity, currency_format),
      Milliunits.fields(:balance, balance, currency_format),
      goal_target_fields(category, currency_format)
    )
  end

  # The category's stored month rows up to the month, oldest first. A list
  # that loaded them with the categories reads them from there.
  def self.stored_rows(category, month)
    rows = category.month_categories
    return rows.where("month <= ?", month).order(:month).to_a unless rows.loaded?

    rows.select { |entry| entry.persisted? && entry.month <= month }.sort_by(&:month)
  end
  private_class_method :stored_rows

  # The row for the month: from the loaded rows when the list loaded them
  # (an unsaved one when the month has none), otherwise Category#month_category_for.
  def self.month_category_for(category, month, stored)
    return category.month_category_for(month) unless category.month_categories.loaded?

    stored.find { |entry| entry.month == month } || category.month_categories.build(month: month)
  end
  private_class_method :month_category_for

  def self.goal_target_fields(category, currency_format)
    return { goal_target_currency: nil, goal_target_formatted: nil } if category.goal_target.nil?

    Milliunits.fields(:goal_target, category.goal_target, currency_format).except(:goal_target)
  end
end
