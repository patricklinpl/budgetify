# Targets of a category (#58 TARGET-01..06, #412). One place computes every
# need, funded, to-go and percentage figure: the target page, the plan grid row,
# the Underfunded, Overfunded and Snoozed filters, Auto-Assign, Quick assign and
# the v1 API goal fields all read it. Built kinds: monthly (Set aside another /
# Refill up to), weekly, yearly, custom (set aside, fill up to, have a balance;
# one-time or repeating every N months) and a loan's debt payment target.
# Weekly every N weeks and repeats in weeks or years are not built.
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

  # Rounds an amount up to a whole cent (10 milliunits).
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
    # Have a balance counts what the category holds: Available in the month,
    # activity included. [reference, view_target/have_balance_assigned_56_79_spent_10]
    # 56.79 assigned and 10.00 spent: Current 46.79.
    return balance_current(category, month) if have_balance?(category)
    # TARGET-DATED-01 [reference, captured 2026-12-14]: the repeating form shares
    # this rule - Funded 56.79 with 56.79 assigned and 10 spent in the month.
    # [inferred] Yearly, one-time and set-aside repeating targets count the same
    # way (money carried in plus Assigned); [engineering] set aside and fill up
    # differ only in how the need is worded.
    return 0 unless refill?(category) || dated_kind?(category)
    return 0 if month.beginning_of_month > Date.current.beginning_of_month
    return 0 if dated_unavailable?(category, month)

    carried(category, month) + assigned(category, month)
  end

  # The v1 goal_overall_funded: carried plus Assigned, also for Have a balance.
  def self.overall_funded(category, month)
    return funded(category, month) unless have_balance?(category)

    carried(category, month) + assigned(category, month)
  end

  # Have a balance: Available in the month, activity included.
  def self.balance_current(category, month)
    carried(category, month) + assigned(category, month) + month_row(category, month)&.activity.to_i
  end

  # [reference] To Go is target minus Funded, floored at zero: Funded 250 on a
  # 200 target showed To Go $0.00; Funded -300 showed To Go $500.00.
  # [reference, validation/past_due_date] a one-time target whose date has
  # passed saved with To Go 0.00. A fraction of a cent is rounded up.
  # [engineering] To Go and percentage count an overspent balance while the
  # need floors it at 0 (N1).
  def self.to_go(category, month)
    return 0 if one_time?(category) && category.goal_target_date.beginning_of_month < Date.current.beginning_of_month

    ceil_to_cent([ category.goal_target.to_i - funded(category, month), 0 ].max)
  end

  # Percentage complete, a whole number from 0 to 100, rounded down.
  # [reference] 46.79 of 200.00 is 23%, 56.79 of 200.00 is 28%.
  def self.percent(category, month)
    goal = category.goal_target.to_i
    return 0 unless goal.positive?

    (funded(category, month) * 100 / goal).clamp(0, 100)
  end

  # Months from the viewed month through the target month, at least 0.
  def self.months_left(category, month)
    date = category.goal_target_date
    return unless date

    [ (date.year * 12 + date.month) - (month.year * 12 + month.month) + 1, 0 ].max
  end

  # The v1 API goal figures for a target this module computes; nil for the
  # kinds it does not (monthly, weekly, debt). [reference] The calculation
  # entities in create_target/yearly_*, edit_target/custom_* and
  # validation/past_due_date: goal_under_funded is this month's need,
  # goal_overall_left To Go, goal_months_to_budget the months left through the
  # target month, goal_overall_funded carried plus Assigned (Funded). For Have a
  # balance goal_overall_funded is also carried plus Assigned (56790 for 56.79
  # assigned and 10.00 spent) while left and percentage stay on the balance:
  # 153210 and 23, under_funded 0 [reference,
  # edit_target/custom_switch_to_have_balance].
  def self.api_figures(category, month)
    empty = { goal_percentage_complete: nil, goal_months_to_budget: nil, goal_under_funded: nil, goal_overall_funded: nil, goal_overall_left: nil }
    return empty unless have_balance?(category) || dated_kind?(category)
   return empty.merge(goal_under_funded: 0) if dated_unavailable?(category, month)
    empty.merge(goal_percentage_complete: percent(category, month), goal_months_to_budget: months_left(category, month),
      goal_under_funded: auto_need(category, month), goal_overall_funded: overall_funded(category, month), goal_overall_left: to_go(category, month))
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

  # The stored row of the month, or nil. It never builds an unsaved row on the
  # association, which the serializer reads from.
  def self.month_row(category, month)
    category.month_categories.find_by(month: month.beginning_of_month)
  end

  def self.assigned(category, month)
    month_row(category, month)&.budgeted.to_i
  end

  # What this month still needs for the page's "assign" sentence and button.
  # Whole cents: [engineering] a target entered through the API with a fraction
  # of a cent is rounded up.
  def self.remaining(category, month)
    return to_go(category, month) if refill?(category)
    # TARGET-DATED-01: the installment is separate from the overall To Go.
    return auto_need(category, month) if dated?(category)
    return 0 unless monthly?(category) || debt?(category)

    ceil_to_cent([ category.goal_target.to_i - assigned(category, month), 0 ].max)
  end

  # Weekly set-aside (NEED, cadence 2, every week; every N weeks is not built).
  def self.weekly?(category)
    category.goal_type == "NEED" && category.goal_cadence == 2 && category.goal_cadence_frequency.to_i <= 1 && category.goal_target_date.nil? && category.goal_target.to_i.positive?
  end

  # Every target with a date that is computed as an installment: yearly, custom
  # one-time and repeating, and a balance by a date.
  def self.dated?(category)
    dated_kind?(category) || (have_balance?(category) && category.goal_target_date.present?)
  end

  # The dated kinds that are not a balance.
  def self.dated_kind?(category)
    yearly?(category) || one_time?(category) || repeating_dated?(category)
  end

  # Yearly (NEED, cadence 13, every year) with its due date. [reference]
  # create_target/yearly_200_due_2027_01_01. Refill up to is
  # goal_needs_whole_amount false [inferred].
  def self.yearly?(category)
    category.goal_type == "NEED" && category.goal_cadence == 13 && category.goal_cadence_frequency.to_i <= 1 &&
      category.goal_target_date.present? && category.goal_target.to_i.positive?
  end

  # Custom, no repeat: an amount by a date, set aside or filled up to.
  # [reference] validation/past_due_date (set aside), edit_target/custom_fill_up_to_*.
  def self.one_time?(category)
    category.goal_type == "NEED" && category.goal_cadence.to_i.zero? &&
      category.goal_target_date.present? && category.goal_target.to_i.positive?
  end

  # Custom, repeating every N months (N 2 or more; cadence 1 without a date is
  # the monthly target). [reference] edit_target/custom_repeat_interval_2
  # (fill up to); set aside every N months is goal_needs_whole_amount true
  # [inferred].
  def self.repeating_dated?(category)
    category.goal_type == "NEED" && category.goal_cadence == 1 && category.goal_cadence_frequency.to_i >= 2 &&
      category.goal_target_date.present? && category.goal_target.to_i.positive?
  end

  # Have a balance: TB without a date, TBD by a date [inferred: v1 spec].
  # [reference] create_target/custom_have_balance_200_no_date.
  def self.have_balance?(category)
    %w[TB TBD].include?(category.goal_type) && category.goal_target.to_i.positive?
  end

  # A dated target that fills up to its amount (goal_needs_whole_amount false)
  # rather than setting the whole amount aside.
  def self.fill_up?(category)
    (one_time?(category) || repeating_dated?(category) || yearly?(category)) && category.goal_needs_whole_amount == false
  end

  # #58 TARGET-MODE-01: the one-time Fill write from the marked capture.
  def self.one_time_fill?(category)
    category.goal_type == "NEED" && category.goal_cadence == 0 && category.goal_cadence_frequency.nil? &&
      category.goal_needs_whole_amount == false && category.goal_day.nil? &&
      category.goal_target_date.present? && category.goal_target.to_i.positive?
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

  # A repeating target outside its analysed period, or a yearly target whose
  # saved date has passed (Date.current > goal_target_date, also later in the due
  # month): no need and no funded or to-go figures; the page and row say the
  # date has passed. [inferred] A yearly target is treated like a repeating one
  # (nothing is guessed after a passed date). Earlier months stay computed.
  def self.dated_unavailable?(category, month)
    return !repeating_dated_period?(category, month) if repeating_dated?(category)
    return false unless yearly?(category)

    Date.current > category.goal_target_date && month.beginning_of_month >= category.goal_target_date.beginning_of_month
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

  # [inferred] "every 2 months by Dec 31" viewed in January shows the next
  # due date Feb 28 2027 and 100.00 this month: the 200.00 over January and
  # February, money carried in not counted, per
  # edit_target/custom_repeat_interval_2.json conflicting calculation entity.
  # Display only, and only for the first repeat after the saved date, in next
  # month's preview; nothing is written. Returns { need:, due: } or nil.
  def self.repeat_preview(category, month:, assigned:)
    return unless repeating_dated?(category) && month == Date.current.beginning_of_month.next_month

    date = category.goal_target_date
    due = date >> category.goal_cadence_frequency
    return unless date >= Date.current && month > date.beginning_of_month && month <= due.beginning_of_month

    months = (due.year * 12 + due.month) - (month.year * 12 + month.month) + 1
    { need: dated_installment_shortfall(category.goal_target.to_i, months, 0, assigned), due: due }
  end

  def self.auto_assignable?(category)
    monthly?(category) || weekly?(category) || dated?(category) || have_balance?(category) || debt?(category)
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
    return 0 if dated_unavailable?(category, month)
    return to_go(category, month) if refill?(category)
    return remaining(category, month) if monthly?(category) || debt?(category)
    if weekly?(category)
      due = weekly_on_day?(category) ? weekly_month_need(category, month) : category.goal_target.to_i
      return ceil_to_cent([ due - assigned(category, month), 0 ].max)
    end
    # [reference, create_target/custom_have_balance_200_no_date] Have a balance
    # with no date needs nothing this month: 200.00 to go, "eventually".
    return 0 unless dated?(category)

    date = category.goal_target_date
    # [reference, validation/past_due_date] a date in an earlier month needs
    # nothing (months below). [inferred] A date earlier in this month still
    # needs the rest this month: targets are computed per month, the recordings
    # only show a date in an earlier month giving To Go 0.00, and API-written
    # dated targets already needed the remainder in their due month
    # (auto_assign_test).
    months = (date.year * 12 + date.month) - (month.year * 12 + month.month) + 1
    return 0 if months < 1

    held = carried(category, month)
    # [inferred] A balance by a date follows the same rule on the balance, so
    # this month's spending counts against it; set aside and fill up to do not.
    # [engineering] The balance is floored at 0: overspending is counted once, by
    # the overspent line of Underfunded, not again by the target.
    held = [ held + month_row(category, month)&.activity.to_i, 0 ].max if have_balance?(category)
    dated_installment_shortfall(category.goal_target.to_i, months, held, assigned(category, month))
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

  # Targets the target page edits and lets the user switch between. Any of
  # them can be replaced by any other without removing it first (#412).
  def self.editable?(category)
    monthly?(category) || weekly_on_day?(category) || dated_kind?(category) || have_balance?(category)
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

  UNKNOWN_SHAPE_MESSAGE = "This category has a different kind of target. Remove it first; replacing it is not built.".freeze
  LOAN_MESSAGE = "A category paired with a loan keeps only its debt payment target.".freeze
  CUSTOM_MODES = %w[set_aside fill_up balance].freeze

  # A target of a shape the editor knows is replaced by any other without
  # removing it first; a loan's paired category keeps only its debt target.
  def self.check_replaceable!(category)
    raise Refused, LOAN_MESSAGE if category.loan_paired?
    raise Refused, UNKNOWN_SHAPE_MESSAGE if any?(category) && !editable?(category)
  end
  private_class_method :check_replaceable!

  def self.set!(category, amount, month:, refill: false)
    raise Refused, POSITIVE_AMOUNT_MESSAGE unless amount.to_i.positive?
    check_replaceable!(category)

    # goal_needs_whole_amount: false marks Refill. Only a deliberate mode
    # switch writes it, so re-saving an older Set aside target keeps its
    # stored nil in the API serialization (no observed contract for rewriting
    # it); switching out of Refill writes true. A target replacing a Have a
    # balance one starts from its cleared nil.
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
    check_replaceable!(category)

    save_target!(category, goal_type: "NEED", goal_cadence: 2, goal_cadence_frequency: 1, goal_target: amount,
      goal_target_date: nil, goal_day: weekday, goal_creation_month: category.goal_creation_month || month)
  end

  # Yearly: an amount by a due date, set aside another or refilled up to.
  # [reference] create_target/yearly_200_due_2027_01_01 (NEED, cadence 13).
  # [unverified] A date that has passed is refused: nothing is guessed about
  # the next year.
  def self.set_yearly!(category, amount, date:, month:, refill: false)
    raise Refused, POSITIVE_AMOUNT_MESSAGE unless amount.to_i.positive?
    raise Refused, "Choose a valid date in the calendar." unless date.is_a?(Date)
    raise Refused, "Choose today or a later date." if date < Date.current
    check_replaceable!(category)

    save_target!(category, goal_type: "NEED", goal_cadence: 13, goal_cadence_frequency: 1,
      goal_target: amount, goal_target_date: date, goal_day: nil, goal_needs_whole_amount: !refill,
      goal_creation_month: category.goal_creation_month || month)
  end

  # Custom: set aside, fill up to, or have a balance of an amount. Set aside and
  # fill up to need a date and can repeat every N months (2 to 99); have a
  # balance has a date only when one is given (TBD, else TB). [reference]
  # create_target/custom_have_balance_200_no_date,
  # edit_target/custom_switch_to_have_balance: have a balance clears the date,
  # cadence, frequency and goal_needs_whole_amount. A one-time date in the past
  # is saved [reference, validation/past_due_date]; a repeating one is refused
  # [unverified: nothing is guessed about a passed date].
  def self.set_custom!(category, amount, mode:, month:, date: nil, repeat_interval: nil)
    raise Refused, POSITIVE_AMOUNT_MESSAGE unless amount.to_i.positive?
    raise Refused, "Choose set aside, fill up to or have a balance of." unless CUSTOM_MODES.include?(mode)

    created = category.goal_creation_month || month
    if mode == "balance"
      raise Refused, "Choose a valid date in the calendar." unless date.nil? || date.is_a?(Date)
      check_replaceable!(category)
      return save_target!(category, goal_type: date ? "TBD" : "TB", goal_cadence: nil, goal_cadence_frequency: nil,
        goal_target: amount, goal_target_date: date, goal_day: nil, goal_needs_whole_amount: nil, goal_creation_month: created)
    end

    raise Refused, "Choose a valid date in the calendar." unless date.is_a?(Date)
    if repeat_interval
      raise Refused, "Choose today or a later date." if date < Date.current
      unless repeat_interval.is_a?(Integer) && repeat_interval.between?(2, 99)
        raise Refused, "Choose how many months between repeats (2 to 99)."
      end
    end
    check_replaceable!(category)

    save_target!(category, goal_type: "NEED", goal_cadence: repeat_interval ? 1 : 0, goal_cadence_frequency: repeat_interval,
      goal_target: amount, goal_target_date: date, goal_day: nil, goal_needs_whole_amount: mode != "fill_up",
      goal_creation_month: created)
  end

  # #58 TARGET-DATED-01: match the capture's repeating monthly configuration.
  def self.set_repeating_dated!(category, amount, date:, month:, repeat_interval:)
    raise Refused, "Choose how many months between repeats (2 to 99)." unless repeat_interval.is_a?(Integer)

    set_custom!(category, amount, mode: "fill_up", month: month, date: date, repeat_interval: repeat_interval)
  end

  def self.set_one_time_fill!(category, amount, date:, month:)
    set_custom!(category, amount, mode: "fill_up", month: month, date: date)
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
    raise Refused, UNKNOWN_SHAPE_MESSAGE if any?(category) && !debt?(category)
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
