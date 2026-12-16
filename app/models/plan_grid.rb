# Budget grid rows for a plan month (issue #56): each category with its
# assigned, activity and available amounts, the same figures as the API.
class PlanGrid
  def self.build(budget, show_hidden: false, month: Date.current.beginning_of_month)
    groups = budget.category_groups.not_deleted.where(internal: false).order(:position, :id)
    groups = groups.where(hidden: false) unless show_hidden
    rows = groups.map do |group|
      categories = group.categories.not_deleted.where(internal: false).order(:position, :id)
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
  # The Underfunded view also includes one bounded scheduled-only case. Overfunded is limited
  # to the directly verified monthly Set aside another case.
  # [engineering] Groups with no matching row are dropped, and a shown group's
  # totals are summed over the rows that are shown. Nothing is written.
  FILTER_LABELS = {
    "overspent" => "Overspent", "money_available" => "Money Available", "underfunded" => "Underfunded", "overfunded" => "Overfunded", "snoozed" => "Snoozed"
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

  # [reference] The standard Overspent chip is red with any cash overspending
  # and yellow only for credit overspending. Reuse the accounting split; a
  # purchase on a card with a positive balance can be cash, not new debt.
  def self.overspent_chip(rows, budget:, month:)
    overspent = rows.flat_map { |entry| entry[:rows].select { |line| overspent?(line) } }
    return [ 0, nil ] if overspent.empty?

    category_ids = overspent.filter_map { |line| line[:category].id unless line[:category].payment? }
    credit_by_category = CreditCardLedger.new(budget).category_credit_activity_for_month(category_ids, month)
    credit_only = true
    overspent.each do |line|
      category = line.fetch(:category)
      if category.payment?
        # Preserve the neutral chip when derived payment rows are the only
        # unresolved kind. This presentation slice covers ordinary categories.
        credit_only = false
        next
      end

      credit_activity = credit_by_category[category.id]
      cash, credit = MonthCategory.overspend_split(line.fetch(:available), line.fetch(:activity), credit_activity)
      return [ overspent.size, :cash ] if cash.positive?

      # A negative Available can also come from moving out assigned money.
      # Don't label an unexplained shortfall as credit overspending.
      credit_only &&= credit.positive? && credit <= -credit_activity
    end
    [ overspent.size, (:credit if credit_only) ]
  end

  def self.overspent?(line)
    line[:available].negative?
  end
  private_class_method :overspent?

  def self.filter(rows, key, month:)
    if key == "underfunded"
      known_needs = AutoAssign.underfunded_category_ids(rows, month: month)
      return restrict_to(rows, known_needs + scheduled_only_underfunded_ids(rows, month))
    end
    return restrict_to(rows, overfunded_category_ids(rows, month)) if key == "overfunded"

    snoozed_ids = if key == "snoozed"
      ids = rows.flat_map { |entry| entry[:rows].filter_map { |line| line[:category].id if MonthlyTarget.any?(line[:category]) } }
      MonthCategory.where(category_id: ids, month: month.beginning_of_month, snoozed: true).pluck(:category_id).to_set
    end
    kept = rows.flat_map do |entry|
      entry[:rows].filter_map do |line|
        matches = case key
        when "overspent" then overspent?(line)
        when "money_available" then line[:available].positive?
        when "snoozed" then snoozed_ids.include?(line[:category].id)
        end
        line[:category].id if matches
      end
    end
    restrict_to(rows, kept)
  end

  # #59 VIEW-FILTER-01 [reference]: a targetless category with one $25
  # scheduled checking outflow due later this month was shown at $24.99
  # Available, but not at $25.00 or $25.01, or after entry at exact funding.
  # [engineering] Only the tested shape is included. This does not change
  # assignments, schedule entry, or Auto-Assign totals.
  def self.scheduled_only_underfunded_ids(rows, month)
    today = Date.current
    return [] unless month.beginning_of_month == today.beginning_of_month

    candidates = rows.reject { |entry| entry[:group].hidden }.flat_map { |entry| entry[:rows] }.filter_map do |row|
      category = row.fetch(:category)
      next if category.hidden || category.payment? || MonthlyTarget.any?(category)
      next unless row[:activity].zero? && row[:available] == row[:assigned]

      [ category.id, row[:available] ]
    end.to_h
    return [] if candidates.empty?

    schedules = ScheduledTransaction.not_deleted.where(category_id: candidates.keys).includes(:account).group_by(&:category_id)
    split_children = ScheduledSubTransaction.not_deleted.joins(:scheduled_transaction).merge(ScheduledTransaction.not_deleted)
    split_categories = split_children.where(category_id: candidates.keys).pluck(:category_id).to_set
    split_schedules = split_children.where(scheduled_transaction_id: schedules.values.flatten.map(&:id)).pluck(:scheduled_transaction_id).to_set

    schedules.filter_map do |id, list|
      next unless list.one? && !split_categories.include?(id)

      schedule = list.first
      account = schedule.account
      next unless account.on_budget? && !account.closed? && !account.deleted? && account.type == "checking"
      next unless schedule.frequency == "never" && schedule.transfer_account_id.nil? && !split_schedules.include?(schedule.id)
      next unless schedule.date_next > today && schedule.date_next <= month.end_of_month && schedule.amount.negative?

      id if candidates.fetch(id) < -schedule.amount
    end
  end
  private_class_method :scheduled_only_underfunded_ids

  # #59 VIEW-FILTER-01 [reference]: a $100 monthly Set aside another target
  # appeared only at $100.01 assigned (not $99.99 or $100); a targetless row
  # with $150 Available stayed out. The probe had no carry or activity.
  # [engineering] Do not generalize to unverified modes or combinations.
  def self.overfunded_category_ids(rows, month)
    candidates = rows.reject { |entry| entry[:group].hidden }.flat_map do |entry|
      entry[:rows].filter_map do |row|
        category = row.fetch(:category)
        next if category.hidden || category.payment? || !MonthlyTarget.monthly?(category) || MonthlyTarget.refill?(category)
        next unless category.goal_cadence_frequency.to_i <= 1 && category.goal_day.nil?
        next unless row[:activity].zero? && row[:available] == row[:assigned] && row[:assigned] > category.goal_target

        category.id
      end
    end
    return candidates if candidates.empty?

    snoozed = MonthCategory.where(category_id: candidates, month: month, snoozed: true).pluck(:category_id)
    scheduled = ScheduledTransaction.not_deleted.where(category_id: candidates).pluck(:category_id)
    split_scheduled = ScheduledSubTransaction.not_deleted.joins(:scheduled_transaction).merge(ScheduledTransaction.not_deleted)
      .where(category_id: candidates).pluck(:category_id)
    candidates - (snoozed + scheduled + split_scheduled)
  end
  private_class_method :overfunded_category_ids
end
