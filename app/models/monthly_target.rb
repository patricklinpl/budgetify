# Monthly "set aside" target for a category (#58 TARGET-01, partial). Only the
# fixture the audit tested is built: a monthly target of an amount, the
# remaining amount for the current month (target minus Assigned, never below
# zero), assigning that remaining amount, and deleting the target. Refill up
# to, weekly and yearly cadences, dated and custom targets, snoozing and
# funding modes are not built (their formulas are untested or U in the audit).
class MonthlyTarget
  class Refused < StandardError; end

  # The fields whose change is an edit of the target (#401).
  CONFIG_FIELDS = %w[goal_type goal_target goal_target_date goal_cadence goal_cadence_frequency goal_day goal_needs_whole_amount].freeze

  # Sets goal_created_on for the unsaved target changes on the category; call
  # it before saving. The target page and the v1 API share this rule. #401
  # [reference] a weekly target created on Dec 14 was stored with
  # goal_created_on 2026-12-14, other target types with the first of the month,
  # and changing the amount reset it to the first of the month.
  # [engineering] Switching another kind of target to weekly is an edit, and a
  # save that changes nothing keeps the date.
  def self.stamp_created_on(category)
    had_target = category.persisted? && (category.goal_type_in_database.present? || !category.goal_target_in_database.nil?)
    if !any?(category)
      category.goal_created_on = nil
    elsif !had_target
      category.goal_created_on = weekly?(category) ? Date.current : Date.current.beginning_of_month
    elsif (category.changes.keys & CONFIG_FIELDS).any?
      category.goal_created_on = Date.current.beginning_of_month
    end
  end

  def self.save_target!(category, attrs)
    category.assign_attributes(attrs)
    stamp_created_on(category)
    category.save!
  end

  # Rounds a non-negative amount up to a whole cent (10 milliunits).
  def self.ceil_to_cent(milliunits)
    (milliunits + 9) / 10 * 10
  end

  # Existing goal fields written through the API: a recurring NEED target with
  # cadence 1 (monthly) and no date.
  def self.monthly?(category)
    category.goal_type == "NEED" && category.goal_cadence == 1 && category.goal_target_date.nil? && category.goal_target.to_i.positive?
  end

  # Debt Payment Target on a loan's paired category (#66 LOAN-06): a monthly
  # payment amount. [reference] Creating it on the paired category and saving
  # 400 monthly showed 400 needed / 0 assigned / 400 underfunded, and the
  # earlier 300 payment stayed recorded (audit 2026-11-23). The YNAB API spec
  # defaults goal_type to DEBT for categories paired to a loan account.
  # #66 LOAN-08 Slice D: the target can also carry a payoff month
  # (goal_target_date) and a due day (goal_day): [reference, captured
  # 2026-12-01] saving payoff Jun 2029 (recomputed amount $340.31) kept the
  # date when the editor was reopened, and "Every 15th" saved as "by the
  # 15th". A nil goal_day is the last day of the month. The "By the 15th of
  # the Month" display text arrives with the panel display slice.

  def self.debt?(category)
    category.goal_type == "DEBT" && category.goal_cadence == 1 && category.goal_target.to_i.positive?
  end

  # #66 LOAN-08 due-day display slice: one formatter for the three due-day
  # surfaces. [reference, captured 2026-12-01] the target panel reads "By
  # the End of the Month" / "By the 15th of the Month", the loan account
  # page's Due line reads "by the End of the Month" / "by the 15th", and
  # the grid row reads "needed by the 31st" / "needed by the 15th" - a
  # nil goal_day is "End of the Month" in words, but the row's concrete
  # last day of the viewed month. [engineering] the row's concrete day in
  # 30-day months and February is unobserved; the viewed month's actual
  # last day is the natural reading. The row call site ships only after
  # the funded-state capture (next-capture list).
  def self.due_phrase(category, month: Date.current)
    day = category.goal_day
    if day
      ordinal = day.ordinalize
      { row: "by the #{ordinal}", panel: "By the #{ordinal} of the Month", account: "by the #{ordinal}" }
    else
      { row: "by the #{month.end_of_month.day.ordinalize}", panel: "By the End of the Month", account: "by the End of the Month" }
    end
  end

  # #58 TARGET-05: a monthly target in "Refill up to" mode (the pinned API's
  # goal_needs_whole_amount false; true or nil is the default "Set aside
  # another" mode, which monthly? covers).
  def self.refill?(category)
    monthly?(category) && category.goal_needs_whole_amount == false
  end

  # [reference, captured 2026-12-14 on the live test plan] Refill Funded in a
  # current or past month counts carried available plus this month's Assigned,
  # unclamped both ways: 100 carried + 0 assigned => Funded 100; 0 carried +
  # 100 assigned with 30 spent (70 available) still Funded 100 (current-month
  # spending does not reduce it); 250 assigned => Funded 250 with To Go 0;
  # -300 assigned => Funded -300 with To Go 500. A future month ignores
  # carryover entirely: carried 100 visible, Funded 0, To Go the full target.
  # [engineering] Negative carryover was not probed (a negative assignment is
  # not one); carried() follows the grid's existing carry rule. Percentage
  # rounding is unobserved; the panel floors toward zero for display.
  def self.funded(category, month)
    # TARGET-DATED-01 [reference, captured 2026-12-14]: the repeating form shares
    # this rule - Funded 56.79 with 56.79 assigned and 10 spent in the month.
    return 0 unless refill?(category) || repeating_dated?(category)
    return 0 if month.beginning_of_month > Date.current.beginning_of_month
    return 0 if repeating_dated?(category) && !repeating_dated_period?(category, month)

    carried(category, month) + assigned(category, month)
  end

  # [reference] To Go is target minus Funded, floored at zero: Funded 250 on a
  # 200 target showed To Go $0.00; Funded -300 showed To Go $500.00.
  def self.to_go(category, month)
    [ category.goal_target.to_i - funded(category, month), 0 ].max
  end

  # #58 TARGET-02 [reference, captured 2026-12-14]: snoozing is per month and
  # current-month only (the control is disabled in a future month). A snoozed
  # category is treated as if it had no target: no grid target pill and no
  # Underfunded amount; the target page keeps showing the target and its Assign
  # affordance stays live. Reactivation at a real month rollover is unobserved.
  def self.snoozed?(category, month)
    entry = category.month_categories.find_by(month: month.beginning_of_month)
    entry&.snoozed? || false
  end

  def self.snooze!(category, month:, snoozed:, history: nil)
    raise Refused, "This category has no target to snooze." unless any?(category)
    raise Refused, "Targets can only be snoozed for the current month." unless month.beginning_of_month == Date.current.beginning_of_month

    category.transaction do
      before = UndoSnapshot.snooze_image(category, month)
      category.month_categories.find_or_create_by!(month: month.beginning_of_month).update!(snoozed: snoozed)
      after = UndoSnapshot.snooze_image(category, month)
      if history && before != after
        history.record!(kind: :target_snooze, before: { "tx" => {}, "sub" => {}, "snooze" => before["snooze"] }, after: { "tx" => {}, "sub" => {}, "snooze" => after["snooze"] })
      end
    end
  end

  def self.any?(category)
    category.goal_type.present? || !category.goal_target.nil?
  end

  def self.assigned(category, month)
    category.month_category_for(month).budgeted.to_i
  end

  def self.remaining(category, month)
    return to_go(category, month) if refill?(category)
    # TARGET-DATED-01: the installment is separate from the overall To Go.
    return auto_need(category, month) if repeating_dated?(category)
    return 0 unless monthly?(category) || debt?(category)

    [ category.goal_target.to_i - assigned(category, month), 0 ].max
  end

  # Weekly set-aside (NEED, cadence 2, every week; every N weeks is not built) and a one-time amount by a date (NEED or
  # TBD with a target date). Built only for Auto-Assign's Underfunded; the
  # target page and the grid bars still treat them as another kind of target.
  def self.weekly?(category)
    category.goal_type == "NEED" && category.goal_cadence == 2 && category.goal_cadence_frequency.to_i <= 1 && category.goal_target_date.nil? && category.goal_target.to_i.positive?
  end

  def self.dated?(category)
    repeating_dated?(category) || (%w[NEED TBD].include?(category.goal_type) && category.goal_cadence.to_i.zero? &&
      category.goal_target_date.present? && category.goal_target.to_i.positive?)
  end

  # TARGET-DATED-01: these two shapes come from the sanitized reference writes.
  def self.repeating_dated?(category)
    category.goal_type == "NEED" && category.goal_cadence == 1 && category.goal_cadence_frequency.to_i >= 2 &&
      category.goal_needs_whole_amount == false && category.goal_target_date.present? && category.goal_target.to_i.positive?
  end

  # #58 TARGET-MODE-01: the one-time Fill write from the marked capture.
  # The older NEED/TBD dated encodings stay read-only under the existing rules.
  def self.one_time_fill?(category)
    category.goal_type == "NEED" && category.goal_cadence == 0 && category.goal_cadence_frequency.nil? &&
      category.goal_needs_whole_amount == false && category.goal_day.nil? &&
      category.goal_target_date.present? && category.goal_target.to_i.positive?
  end

  # The one-time capture starts without carry and counts Assigned despite
  # current-month cash spending. Limit this panel readout to that shape;
  # amounts carried in, credit activity, and negative or surplus funding need
  # their own reference evidence. This does not change the installment math.
  def self.one_time_fill_progress(category, month)
    return unless one_time_fill?(category) && month == Date.current.beginning_of_month && Date.current <= category.goal_target_date
    return unless carried(category, month).zero?

    row = category.month_category_for(month)
    funded = row.budgeted.to_i
    goal = category.goal_target.to_i
    return unless funded.between?(0, goal) && row.activity.to_i.between?(-funded, 0) && row.credit_activity.to_i.zero?

    { funded: funded, to_go: goal - funded, percent: funded * 100 / goal }
  end

  # The analysis stops at the saved date. An elapsed date never starts a
  # new cycle and future-month previews are computed separately without writes.
  def self.repeating_dated_period?(category, month)
    return false unless repeating_dated?(category)

    month = month.beginning_of_month
    today = Date.current
    return false if month > today.beginning_of_month || month > category.goal_target_date.beginning_of_month
    return false if month == today.beginning_of_month && today > category.goal_target_date

    category.goal_created_on.nil? || month >= category.goal_created_on.beginning_of_month
  end

  # #58 TARGET-DATED-01: in the next-month due-month preview the installment
  # is the full amount left (there is only one month left). Do not use the
  # live Auto-Assign result, which intentionally cannot project future months.
  def self.repeating_dated_due_preview(category, month:, assigned:, carried:)
    return unless repeating_dated?(category) && month == Date.current.beginning_of_month.next_month &&
      month == category.goal_target_date.beginning_of_month

    # Current-month activity is in Available, but is not itself funding.
    dated_installment_shortfall(category.goal_target.to_i, 1, carried, assigned)
  end

  def self.auto_assignable?(category)
    monthly?(category) || weekly?(category) || dated?(category) || debt?(category)
  end

  # What Underfunded adds for this category's target this month. The target
  # page and the grid row show the same figure.
  # [reference] Monthly: target minus Assigned. Weekly: the month's due
  # weekdays on or after goal_created_on (weekly_month_need), less Assigned:
  # 200 a week by Saturday, created Dec 14, 2026, needs 400 in December, 1,000
  # in January and 800 in February. [inferred] The earlier observation "10 a
  # week needs 10 and 120 needs 120" fits a target created when one due weekday
  # was left in the month. [engineering] A weekly target without a day
  # (possible through the API) needs one week's amount less Assigned.
  # Dated (observed): what is still short of the target by its date, split over
  # the months from this one through the target month, less Assigned this
  # month. 200 by Dec 1 viewed in November with nothing assigned needed 100;
  # with 90 assigned it needed 10; viewed in December with those 90 carried
  # over it needed 110.
  # [reference for a yearly target, inferred for dated] A split is rounded up
  # to a whole cent: 200 over three months is 66.67. [engineering] Weekly and
  # dated needs never carry a fraction of a cent.
  def self.auto_need(category, month)
    # [reference] snoozed: "the category won't show as underfunded".
    return 0 if snoozed?(category, month)
    # [reference] LOAN-06: a debt payment target needs its full monthly
    # amount less Assigned (0 assigned, 400 monthly => 400 needed / 400
    # underfunded); a payment made from the category does not reduce it.
    # [reference, captured 2026-12-14] a Refill category's Underfunded is its
    # To Go: carried 100 => 100 underfunded; -300 assigned => 500 underfunded.
    return 0 if repeating_dated?(category) && !repeating_dated_period?(category, month)
    return to_go(category, month) if refill?(category)
    return remaining(category, month) if monthly?(category) || debt?(category)
    if weekly?(category)
      due = weekly_on_day?(category) ? weekly_month_need(category, month) : category.goal_target.to_i
      return ceil_to_cent([ due - assigned(category, month), 0 ].max)
    end
    return 0 unless dated?(category)

    date = category.goal_target_date
    months = (date.year * 12 + date.month) - (month.year * 12 + month.month) + 1
    return 0 if months < 1

    dated_installment_shortfall(category.goal_target.to_i, months, carried(category, month), assigned(category, month))
  end

  def self.dated_installment_shortfall(goal, months, carried, assigned)
    short = [ goal - carried, 0 ].max
    installment = ceil_to_cent((short + months - 1) / months)
    ceil_to_cent([ installment - assigned, 0 ].max)
  end
  private_class_method :dated_installment_shortfall

  # Available carried into the month: earlier months' budgeted plus activity,
  # with a negative month ending at 0 (the same carry the grid uses).
  def self.carried(category, month)
    balance = 0
    category.month_categories.where("month < ?", month).order(:month).each do |entry|
      balance += entry.budgeted.to_i + entry.activity.to_i
      balance = 0 if balance.negative?
    end
    balance
  end

  # #58 TARGET-03: a weekly target edited on the target page names its day
  # of the week (goal_day 0 = Sunday .. 6 = Saturday, per the pinned API
  # spec). A weekly target without a day (possible through the API) is shown
  # but not edited here.
  def self.weekly_on_day?(category)
    weekly?(category) && category.goal_day.is_a?(Integer) && category.goal_day.between?(0, 6)
  end

  # Targets the target page edits and lets the user switch between.
  def self.editable?(category)
    monthly?(category) || weekly_on_day?(category) || repeating_dated?(category) || one_time_fill?(category)
  end

  # Dates in the month that fall on the weekday. [reference] TARGET-03:
  # Saturdays in December 2026 are the 5th, 12th, 19th and 26th.
  def self.weekday_dates(month, weekday)
    (month.beginning_of_month..month.end_of_month).select { |date| date.wday == weekday }
  end

  # The due weekdays in the month on or after goal_created_on; all of them for
  # a target saved before that date was stored.
  def self.weekly_due_dates(category, month)
    dates = weekday_dates(month, category.goal_day)
    since = category.goal_created_on
    since ? dates.select { |date| date >= since } : dates
  end

  # [reference] TARGET-03 and #401: weekly 200 on Saturday needs 800 in
  # December 2026 (four Saturdays) when created in an earlier month, and 400
  # when created on Dec 14 (the 19th and 26th). auto_need takes Assigned off.
  def self.weekly_month_need(category, month)
    category.goal_target.to_i * weekly_due_dates(category, month).size
  end

  # [reference] the wording for a monthly target: fixtures targets/validation/
  # *.json (#403). [inferred] the same wording for weekly and debt targets;
  # both fixtures are of a monthly target.
  POSITIVE_AMOUNT_MESSAGE = "Targets require a positive amount.".freeze

  def self.set!(category, amount, month:, refill: false)
    raise Refused, POSITIVE_AMOUNT_MESSAGE unless amount.to_i.positive?
    raise Refused, "This category has a different kind of target. Remove it first; replacing it is not built." if any?(category) && !editable?(category)

    # goal_needs_whole_amount: false marks Refill. Only a deliberate mode
    # switch writes it, so re-saving an older Set aside target keeps its
    # stored nil in the API serialization (no observed contract for rewriting
    # it); switching out of Refill writes true.
    attrs = { goal_type: "NEED", goal_cadence: 1, goal_cadence_frequency: 1, goal_target: amount,
      goal_target_date: nil, goal_day: nil, goal_creation_month: category.goal_creation_month || month }
    if refill
      attrs[:goal_needs_whole_amount] = false
    elsif category.goal_needs_whole_amount == false
      attrs[:goal_needs_whole_amount] = true
    end
    save_target!(category, attrs)
  end

  def self.set_weekly!(category, amount, weekday:, month:)
    raise Refused, POSITIVE_AMOUNT_MESSAGE unless amount.to_i.positive?
    raise Refused, "Choose a day of the week." unless weekday.is_a?(Integer) && weekday.between?(0, 6)
    raise Refused, "This category has a different kind of target. Remove it first; replacing it is not built." if any?(category) && !editable?(category)

    save_target!(category, goal_type: "NEED", goal_cadence: 2, goal_cadence_frequency: 1, goal_target: amount,
      goal_target_date: nil, goal_day: weekday, goal_creation_month: category.goal_creation_month || month)
  end

  # #58 TARGET-DATED-01: match the capture's repeating monthly configuration.
  # Legacy dated targets not matching either editor shape remain read-only.
  def self.set_repeating_dated!(category, amount, date:, month:, repeat_interval:)
    raise Refused, POSITIVE_AMOUNT_MESSAGE unless amount.to_i.positive?
    raise Refused, "Choose a date." unless date.is_a?(Date)
    raise Refused, "Choose today or a later date." if date < Date.current
    unless repeat_interval.is_a?(Integer) && repeat_interval.between?(2, 99)
      raise Refused, "Choose how many months between repeats (2 to 99)."
    end
    raise Refused, "This category has a different kind of target. Remove it first; replacing it is not built." if any?(category) && !editable?(category)

    save_target!(category, goal_type: "NEED", goal_cadence: 1, goal_cadence_frequency: repeat_interval,
      goal_target: amount, goal_target_date: date, goal_day: nil, goal_needs_whole_amount: false,
      goal_creation_month: category.goal_creation_month || month)
  end

  def self.set_one_time_fill!(category, amount, date:, month:)
    raise Refused, POSITIVE_AMOUNT_MESSAGE unless amount.to_i.positive?
    raise Refused, "Choose a valid date in the calendar." unless date.is_a?(Date)
    raise Refused, "Choose today or a later date." if date < Date.current
    raise Refused, "This category has a different kind of target. Remove it first; replacing it is not built." if any?(category) && !editable?(category)

    save_target!(category, goal_type: "NEED", goal_cadence: 0, goal_cadence_frequency: nil,
      goal_target: amount, goal_target_date: date, goal_day: nil, goal_needs_whole_amount: false,
      goal_creation_month: category.goal_creation_month || month)
  end

  # Runs a target change and records one Undo step holding the category's
  # target fields before and after (TARGET-03: Undo restores the previous
  # configuration; no assignment or balance is touched). Nothing is recorded
  # when the fields did not change.
  def self.change_with_undo!(category, history:)
    category.transaction do
      before = UndoSnapshot.target_image(category)
      yield
      after = UndoSnapshot.target_image(category)
      if history && before != after
        history.record!(kind: :target, before: { "tx" => {}, "sub" => {}, "target" => before }, after: { "tx" => {}, "sub" => {}, "target" => after })
      end
    end
  end

  def self.set_debt!(category, amount, month:, payoff_month: nil, due_day: nil)
    raise Refused, POSITIVE_AMOUNT_MESSAGE unless amount.to_i.positive?
    raise Refused, "This category has a different kind of target. Remove it first; replacing it is not built." if any?(category) && !debt?(category)
    raise Refused, "A debt payment target belongs on a category paired with an open loan account." unless category.loan_paired?
    unless due_day.nil? || (due_day.is_a?(Integer) && due_day.between?(1, 31))
      raise Refused, "Choose a day of the month from 1 to 31."
    end
    if payoff_month && payoff_month < month.beginning_of_month
      raise Refused, "Choose a payoff month from this month on."
    end

    save_target!(category, goal_type: "DEBT", goal_cadence: 1, goal_cadence_frequency: 1, goal_target: amount,
      goal_target_date: payoff_month&.beginning_of_month, goal_day: due_day,
      goal_creation_month: category.goal_creation_month || month)
  end

  def self.clear!(category)
    category.update!(goal_type: nil, goal_target: nil, goal_target_date: nil, goal_cadence: nil, goal_cadence_frequency: nil,
      goal_day: nil, goal_creation_month: nil, goal_created_on: nil, goal_needs_whole_amount: nil)
  end

  # Assigns the remaining amount, bound to the amount the page showed so a
  # stale confirm is refused and nothing changes.
  def self.assign_remaining!(budget:, category:, month:, user:, expected_remaining:)
    raise Refused, "This category has no monthly target." unless monthly?(category) || debt?(category)

    category.with_lock do
      remaining = self.remaining(category, month)
      raise Refused, "The remaining amount changed. Review and try again." unless expected_remaining == remaining
      raise Refused, "Nothing remains to assign." if remaining.zero?

      saved = MonthAssignment.set!(budget: budget, category: category, month: month,
        amount: assigned(category, month) + remaining, user: user)
      raise Refused, "#{saved.errors.full_messages.to_sentence}." if saved.errors.any?

      remaining
    end
  end
end
