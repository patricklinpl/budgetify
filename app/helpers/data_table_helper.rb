module DataTableHelper
  PILL_LABELS = {
    positive: "Funded",
    underfunded: "Underfunded",
    negative: "Overspent",
    zero: "Zero"
  }.freeze

  # What Hide Amounts shows in place of an amount; matches MASK in
  # amount_privacy_controller.js. Used for the server-rendered masked variants
  # (data-private-text, data-private-aria-label) of text that mixes amounts with
  # names or dates.
  HIDDEN_AMOUNT = "•••••".freeze

  # An amount that is a whole element, so Hide Amounts masks it in any currency
  # format. Wrap only the amount, never text around it.
  def money_span(text)
    tag.span(text, class: "money")
  end

  # A flash or error sentence given as parts, each amount as { "money" => text }:
  # the amounts become their own money elements and everything else stays
  # escaped text.
  def money_message(parts)
    safe_join(parts.map { |part| part.is_a?(Hash) ? money_span(part["money"]) : part })
  end

  # The notice flash, with its amounts marked when the controller gave parts
  # (MoneyNotice).
  def money_notice
    flash[:notice_parts] ? money_message(flash[:notice_parts]) : notice
  end

  # Amounts are milliunits. Display format is a placeholder until plan currency
  # settings land (#54 PLAN-03).
  def data_table_money(milliunits)
    number_to_currency(milliunits / 1000.0)
  end

  # TAB-03: status pill. The glyph comes from the token-driven ::before and the
  # label is available to assistive tech, so meaning does not rely on color.
  def status_pill(kind, milliunits, text: nil)
    kind = kind.to_sym
    tag.span(class: "status-pill status-pill--#{kind}") do
      safe_join([ tag.span(PILL_LABELS.fetch(kind), class: "data-table__sr"), text || data_table_money(milliunits) ])
    end
  end

  # Plan grid: Assigned this month against the plan's monthly target amount, only
  # for the built monthly target (MonthlyTarget.monthly?) and a loan's Debt
  # Payment Target (MonthlyTarget.debt?, #66 LOAN-06). It states two existing
  # facts and makes no claim about funding, carryover or the target mode. The
  # meter value is clamped for display; assigned is the actual amount.
  # #66 LOAN-08 funded-state slice: a debt target's row follows YNAB's
  # funded-state wording [reference, captured 2026-12-01]: nothing assigned
  # reads "$400.00 needed by the 31st", partially funded reads "$200.00
  # more needed by the 31st" (the remaining amount), and fully funded reads
  # "Funded" with no amount or by-phrase. The due day is the target's due
  # day ("by the 15th") or the viewed month's last day. A monthly target's
  # row keeps the assigned-of text; its funded-state wording is not captured.
  def target_need(category, assigned, format, month)
    return unless MonthlyTarget.auto_assignable?(category)
    # #58 TARGET-02 [reference]: a snoozed category is treated as if it had no
    # target, so the row shows no pill for that month.
    return if MonthlyTarget.snoozed?(category, month)
    return if MonthlyTarget.dated_unavailable?(category, month)
    return weekly_or_dated_need(category, assigned, format, month) if MonthlyTarget.weekly?(category) || MonthlyTarget.dated?(category)
    return balance_need(category, format, month) if MonthlyTarget.have_balance?(category)

    target = category.goal_target.to_i
    remaining = MonthlyTarget.remaining(category, month)
    if MonthlyTarget.debt?(category)
      due = MonthlyTarget.due_phrase(category)[:row]
      text = if remaining.zero?
        "Funded"
      elsif remaining < target
        safe_join([ grid_money(format, remaining), " more needed ", due ])
      else
        safe_join([ grid_money(format, remaining), " needed ", due ])
      end
      return { target: target, shown: assigned.to_i.clamp(0, target), remaining: remaining, more: nil, text: text }
    end

    { target: target, shown: assigned.to_i.clamp(0, target), remaining: remaining,
      more: (safe_join([ grid_money(format, remaining), " more needed this month" ]) if remaining.positive?),
      text: safe_join([ grid_money(format, assigned.to_i), " assigned of ", grid_money(format, target), " monthly target" ]) }
  end

  # Have a balance with no date [reference, create_target/custom_have_balance_200_no_date,
  # view_target/have_balance_assigned_56_79_spent_10]: nothing is needed this
  # month; the row reads "$200.00 needed eventually", or "$153.21 more needed
  # eventually" once something is in it. [engineering] "Funded" when the balance is met.
  def balance_need(category, format, month)
    target = category.goal_target.to_i
    current = MonthlyTarget.funded(category, month)
    to_go = MonthlyTarget.to_go(category, month)
    text = if to_go.zero?
      "Funded"
    elsif current.positive?
      safe_join([ grid_money(format, to_go), " more needed eventually" ])
    else
      safe_join([ grid_money(format, to_go), " needed eventually" ])
    end
    { target: target, shown: current.clamp(0, target), remaining: 0, more: nil, text: text }
  end

  # The title of a dated or balance target as YNAB words it [reference]: "Set
  # Aside Another $200.00 Each Year By Feb 5 2027", "Have a Balance of $200.00
  # Eventually", "Fill Up to $200.00 By Dec 31 2026", "Refill Up to $200.00
  # Every 2 Months By Dec 31 2026". [inferred] The other combinations follow
  # the same pattern.
  def dated_target_title(category, format)
    amount = money_with_exact(format, category.goal_target)
    date = category.goal_target_date&.strftime("%b %-d %Y")
    if MonthlyTarget.have_balance?(category)
      return safe_join([ "Have a Balance of ", amount, date ? " By #{date}" : " Eventually" ])
    end

    fill = MonthlyTarget.fill_up?(category)
    verb = MonthlyTarget.repeating_dated?(category) || MonthlyTarget.yearly?(category) ? (fill ? "Refill Up to" : "Set Aside Another") : (fill ? "Fill Up to" : "Set Aside Another")
    every = if MonthlyTarget.yearly?(category)
      " Each Year"
    elsif MonthlyTarget.repeating_dated?(category)
      " Every #{category.goal_cadence_frequency} Months"
    end
    safe_join([ "#{verb} ", amount, "#{every} By #{date}" ])
  end

  def repeating_dated_unavailable_text(category)
    if Date.current > category.goal_target_date
      "This target's saved due date has passed. The next repeat isn't calculated here."
    else
      "Target funding isn't available for this month."
    end
  end

  # #401: a weekly or dated target's row states the same need as Underfunded
  # and Auto-Assign (MonthlyTarget.auto_need). [engineering] The wording is ours.
  def weekly_or_dated_need(category, assigned, format, month)
    remaining = MonthlyTarget.auto_need(category, month)
    funded = [ assigned.to_i, 0 ].max
    target = [ remaining + funded, 1 ].max
    { target: target, shown: funded.clamp(0, target), remaining: remaining, more: nil,
      text: remaining.positive? ? safe_join([ grid_money(format, remaining), " more needed this month" ]) : "Nothing more needed this month" }
  end

  # Budget grid amount in the plan's currency format. When the stored value is
  # finer than the display digits (possible through the API), the exact value is
  # printed next to it so rounding never hides money. The amount and the exact
  # value are separate money elements (#59 VIEW-05), so Hide Amounts masks them
  # in any currency format without changing the layout around them.
  def grid_money(format, milliunits)
    text = format.format_milliunits(milliunits)
    scale = 10**(3 - format.decimal_digits.to_i.clamp(0, 3))
    return money_span(text) if (milliunits % scale).zero?

    sign = milliunits.negative? ? "-" : ""
    whole, fraction = milliunits.abs.divmod(1000)
    exact = "#{sign}#{whole}.#{fraction.to_s.rjust(3, '0')}"
    safe_join([ money_span(text), tag.span("exact #{exact}", class: "budget-grid__exact") ], " ")
  end

  # Row headers preserve category labels. Mark the complete amount explicitly,
  # including any exact milliunit value, for Hide Amounts.
  def preview_amount(format, milliunits)
    tag.span(money_with_exact(format, milliunits, element: false), class: "money", data: { private_text: HIDDEN_AMOUNT })
  end

  # Amount for confirmations and prose: the plan-format text, plus the exact
  # value when it is finer than the display digits, so the amount a confirm
  # button commits is never only shown rounded. A money element by default, so
  # Hide Amounts masks it; pass element: false where the caller builds a plain
  # string (a message part, an <option>).
  def money_with_exact(format, milliunits, element: true)
    text = format.format_milliunits(milliunits)
    scale = 10**(3 - format.decimal_digits.to_i.clamp(0, 3))
    plain = if (milliunits % scale).zero?
      text
    else
      sign = milliunits.negative? ? "-" : ""
      whole, fraction = milliunits.abs.divmod(1000)
      "#{text} (exact #{sign}#{whole}.#{fraction.to_s.rjust(3, '0')})"
    end
    element ? money_span(plain) : plain
  end
end
