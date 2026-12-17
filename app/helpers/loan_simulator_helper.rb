# Payoff simulator setup for a loan's edit page (#66 LOAN-02).
module LoanSimulatorHelper
  # [reference, 2026-11-30] the Monthly Payment input defaults to the loan's
  # paired Debt Payment Target ("$400.00 is your current monthly target."),
  # falling back to the required minimum payment.
  #
  # [reference] first payment month = the month after the loan's latest
  # activity (opening row or payment): a loan opened 2026-11-23 showed a
  # December first payment both on 2026-11-30 (paid that month) and on
  # 2026-12-01 (unpaid since), and a fresh loan opened 2026-11-30 showed
  # December too. [engineering] for a loan stale by more than a month the
  # anchor never projects into the past: it floors at the current month
  # (unobserved case).
  # [reference] first payment month = the month after the loan's latest
  # activity (opening row or payment): a loan opened 2026-11-23 showed a
  # December first payment both on 2026-11-30 (paid that month) and on
  # 2026-12-01 (unpaid since), and a fresh loan opened 2026-11-30 showed
  # December too. [engineering] for a loan stale by more than a month the
  # anchor never projects into the past: it floors at the current month
  # (unobserved case).
  def loan_first_payment_month(account)
    last_activity = account.transactions.not_deleted.maximum(:date) || Date.current
    [ last_activity.next_month.beginning_of_month, Date.current.beginning_of_month ].max
  end

  def loan_simulator_setup(account)
    return nil unless account.loan? && !account.closed? && account.interest_rate && account.minimum_payment

    paired = account.paired_category
    target = paired && MonthlyTarget.debt?(paired) ? paired.goal_target.to_i : 0
    principal = [ -account.balance, 0 ].max
    {
      principal: principal,
      rate: account.interest_rate,
      minimum: account.minimum_payment,
      escrow: account.escrow.to_i,
      target: target.positive? ? target : nil,
      payment: target.positive? ? target : account.minimum_payment,
      first_payment_month: loan_first_payment_month(account),
      extra_month_label: Date.current.strftime("%b"),
      # #66 LOAN-08: the never-state's exact interest and its display
      # figure [reference, captured 2026-12-01] - exact decimal values for
      # the page's threshold checks, never float-derived.
      exact_interest: LoanPayoff.exact_month_interest(principal, account.interest_rate).to_f,
      warning_figure: LoanPayoff.warning_figure(principal, account.interest_rate)
    }
  end

  # Debt Payment Target editor setup (#66 LOAN-08 Slice D): the paired
  # loan's figures plus the saved payoff month and due day so the editor can
  # recompute amount <-> date both ways in-page. The payoff month shown for
  # a date-less target is the forward projection of its amount
  # [reference, captured 2026-12-01: the editor for the saved $400/mo
  # target opened showing Payoff Date Feb 2029].
  def debt_target_setup(category)
    account = category.paired_loan_account
    return nil unless account && account.interest_rate && account.minimum_payment

    principal = [ -account.balance, 0 ].max
    first = loan_first_payment_month(account)
    amount = MonthlyTarget.debt?(category) ? category.goal_target.to_i : account.minimum_payment
    net = amount - account.escrow.to_i
    projected = LoanPayoff.project(principal: principal, rate_percent: account.interest_rate, payment: net)
    # [reference, captured 2026-12-01] a target below the monthly interest
    # is WARNED about but accepted, and the editor degenerates: the payoff
    # date clears, the summary shows Time Remaining "-1 months" with
    # Remaining to Pay / Principal / Interest all $0.00, and the
    # extra/savings/time lines vanish.
    # [reference, captured 2026-12-01] the warning and the degenerate
    # summary trigger at or below the EXACT unrounded monthly interest
    # (equality warns: 48.75 at 9750 @ 6%), not at the projection's
    # float-derived boundary.
    never_pays = LoanPayoff.warning_threshold?(principal: principal, rate_percent: account.interest_rate, payment: net)
    # [engineering] a payment that never pays off shows no date; fall back
    # to the first payment month so the picker has a value (unobserved).
    shown_month = category.goal_target_date ||
      (projected.status == :paid_off ? projected.payoff_month(first) : first)
    # Initial summary values, recomputed live by the debt-target controller.
    neutral = LoanPayoff.project(principal: principal, rate_percent: account.interest_rate,
      payment: account.minimum_payment - account.escrow.to_i)
    months_remaining = (shown_month.year * 12 + shown_month.month) - (first.year * 12 + first.month)
    {
      account: account,
      principal: principal,
      rate: account.interest_rate,
      minimum: account.minimum_payment,
      escrow: account.escrow.to_i,
      amount: amount,
      first_payment_month: first,
      payoff_month: shown_month.beginning_of_month,
      due_day: category.goal_day,
      never_pays: never_pays,
      # [reference, captured 2026-12-01] the warning's figure is the exact
      # interest rounded up to the cent plus one cent ($48.76 at 9750 @
      # 6%, $56.89 at 9750 @ 7%) - this settles the earlier one-cent
      # deviation note; exact_month_interest feeds the JS threshold check.
      monthly_interest: LoanPayoff.warning_figure(principal, account.interest_rate),
      exact_interest: LoanPayoff.exact_month_interest(principal, account.interest_rate).to_f,
      time_remaining: never_pays ? "-1 months" : LoanPayoff.editor_time_span(months_remaining),
      remaining_to_pay: never_pays ? 0 : projected.total_payment,
      summary_principal: never_pays ? 0 : principal,
      interest: never_pays ? 0 : projected.interest_accrued,
      plan: projected,
      neutral: neutral,
      savings: LoanPayoff.savings(neutral: neutral, plan: projected)
    }
  end

  # [reference, captured 2026-12-01] a loan whose paired Debt Payment
  # Target is at or below the estimated monthly interest carries a
  # persistent warning on the account page: "We estimate the interest
  # charges for this loan will be greater than your monthly target.
  # Increase your target to at least $X, or to the account minimum of $Y".
  # X is the month-start-balance interest rounded up to the cent plus one
  # cent ($48.76 at 9750 @ 6%, $56.89 at 9750 @ 7%; this settles the
  # earlier one-cent deviation note), and the trigger is the exact
  # unrounded interest, equality included, as in the target editor and
  # the simulator.
  def loan_below_interest_warning(account, fmt)
    return nil unless account.loan? && !account.closed? && account.interest_rate && account.minimum_payment

    category = account.paired_category
    return nil unless category && MonthlyTarget.debt?(category)

    principal = account.month_start_balance(Date.current).abs
    return nil unless LoanPayoff.warning_threshold?(principal: principal, rate_percent: account.interest_rate, payment: category.goal_target.to_i)

    figure = LoanPayoff.warning_figure(principal, account.interest_rate)
    safe_join([
      "We estimate the interest charges for this loan will be greater than your monthly target. Increase your target to at least ",
      money_with_exact(fmt, figure),
      ", or to the account minimum of ",
      money_with_exact(fmt, account.minimum_payment)
    ])
  end

  # #66 LOAN-08: "Payoff Date" on the loan page. See LoanPayoff.header_month
  # for the rule and its [inference] status. Nil when the loan has no rate
  # or payment, is closed, or never pays off.
  def loan_payoff_header(account, today = Date.current)
    return nil unless account.loan? && !account.closed? && account.interest_rate && account.minimum_payment

    category = account.paired_category
    target = category && MonthlyTarget.debt?(category) ? category.goal_target.to_i : account.minimum_payment
    payments = account.transactions.not_deleted
      .where(loan_kind: nil).where.not(transfer_account_id: nil).where("amount > 0")
      .where("date >= ? AND date < ?", today.beginning_of_month, today.beginning_of_month.next_month).pluck(:amount)
    month = LoanPayoff.header_month(
      start_balance: account.month_start_balance(today).abs,
      interest: account.estimated_month_interest(today),
      rate_percent: account.interest_rate, target: target, escrow: account.escrow.to_i,
      payments: payments, today: today
    )
    month && month.strftime("%b %Y")
  end

  # #66 LOAN-08: the stat strip's values, in display order [reference,
  # captured 2026-12-02]. Escrow appears only when set; a closed loan keeps
  # its rate, minimum and escrow, and its payoff date reads "--".
  def loan_header_stats(account)
    rate = account.interest_rate && "#{number_with_precision(account.interest_rate, precision: 3, strip_insignificant_zeros: true)}%"
    stats = [
      { label: "Remaining Balance", value: shell_money(-account.balance) },
      { label: "Interest Rate", value: rate || "--" },
      { label: "Minimum Payment", value: account.minimum_payment ? shell_money(account.minimum_payment) : "--" }
    ]
    stats << { label: "Escrow", value: shell_money(account.escrow.to_i) } if account.escrow.to_i.positive?
    stats << { label: "Payoff Date", value: loan_payoff_header(account) || "--" }
  end

  LOAN_SUBTYPE_LABELS = {
    "mortgage" => "Mortgage", "autoLoan" => "Auto Loan", "studentLoan" => "Student Loan",
    "personalLoan" => "Personal Loan", "medicalDebt" => "Medical Debt", "otherDebt" => "Other Debt"
  }.freeze

  # #66 LOAN-08 loan page header line. [reference, captured 2026-12-02] under
  # the title YNAB shows the subtype name and a lock with "Updated never" on
  # a new loan and "Updated 9 days ago" on an older one. [engineering] what
  # counts as an update is unobserved: here it is the latest Manual Balance
  # Adjustment (the Update Balance action); "today" and "1 day ago" wording
  # is also unobserved.
  def loan_subtype_label(account)
    LOAN_SUBTYPE_LABELS.fetch(account.type, account.type.to_s.titleize)
  end

  def loan_updated_label(account, today: Date.current)
    last = account.transactions.not_deleted.joins(:payee).where("name_key(payees.name) = ?", NameCheck.key(Account::ADJUSTMENT_PAYEE_NAME)).maximum(:date)
    checked = account.balance_checked_at&.to_date
    last = [ last, checked ].compact.max
    return "Updated never" unless last
    days = (today - last).to_i
    return "Updated today" if days <= 0
    "Updated #{days} #{'day'.pluralize(days)} ago"
  end

  # #66 LOAN-08 "Your Loan's Progress" figures. [reference, captured
  # 2026-12-02] a $400 payment on a $9,750 loan at 7% (estimated interest
  # $56.88) left $9,406.88 and read "$343 (3.5%) Paid So Far": paid is the
  # principal that reached the loan (the loan-side payment rows, interest
  # held back), whole dollars, and the percent truncates to a tenth (an
  # earlier $250 on $9,750 read 2.5%, not 2.6%). Balance Remaining reads
  # 100 - that percent (96.5%). [reference, captured 2026-12-02, #302] the
  # denominator is paid + remaining, not the opening row: a $9,750 loan with
  # $250 paid that reached $0.00 through an Update Balance adjustment read
  # "$250 (100.0%) Paid So Far". [engineering] a zero denominator (no
  # payments and no balance) hides the percent.
  def loan_progress(account)
    paid = account.transactions.not_deleted.where(loan_kind: nil).where.not(transfer_account_id: nil)
      .where("amount > 0").sum(:amount)
    # The estimated-interest and escrow rows a payment holds back are
    # negative loan-side rows; they come off the payment, leaving principal.
    paid += account.transactions.not_deleted.where(loan_kind: Account::LOAN_PAYMENT_SIDE_KINDS).sum(:amount)
    paid = [ paid, 0 ].max
    total = paid + [ -account.balance, 0 ].max
    pct = total.positive? ? ((BigDecimal(paid.to_s) * 1000 / total).floor / 10.0) : nil
    footer = nil
    if account.interest_rate && account.minimum_payment && !account.closed?
      plan = LoanPayoff.project(principal: [ -account.balance, 0 ].max, rate_percent: account.interest_rate,
        payment: account.minimum_payment - account.escrow.to_i)
      footer = LoanPayoff.editor_time_span(plan.payments_remaining) if plan.status == :paid_off
    end
    { paid: paid, paid_pct: pct, remaining_pct: pct && (100 - pct).round(1), time_to_payoff: footer }
  end

  # #66 LOAN-08 "Account Activity" on the loan page, grouped by month.
  # [reference, captured 2026-12-02] each month is a section headed by its
  # name and the loan balance at month end; inside it "Payments" lists each
  # payment as "$X from <source> on <Month D>" (or "No payments this month"),
  # then "Interest Charges This Month" (Estimated), "Escrow Held / Set aside
  # by your lender", and "Other Activity" for everything else (the initial
  # balance row, fees, credits, adjustments). [reference, 2026-11-30] a
  # recorded interest reads "Edited on <Month D>". [engineering] newest month
  # first, from the loan's first row to the current month; the order of the
  # lines inside Other Activity is unobserved.
  def loan_activity_groups(account, today = Date.current)
    rows = account.transactions.not_deleted.includes(:transfer_account).order(:date, :created_at).to_a
    return [] if rows.empty?

    first = [ rows.first.date.beginning_of_month, today.beginning_of_month ].min
    months = []
    cursor = today.beginning_of_month
    while cursor >= first
      months << cursor
      cursor = cursor.prev_month
    end
    months.map do |month|
      in_month = rows.select { |row| row.date.beginning_of_month == month }
      payments = in_month.select { |row| row.loan_kind.nil? && row.transfer_account_id.present? && row.amount.to_i.positive? }
      interest = in_month.select { |row| %w[interest interest_estimated].include?(row.loan_kind) }
      escrow = in_month.select { |row| [ "escrow", Account::ESCROW_HOLD_KIND ].include?(row.loan_kind) }
      other = in_month - payments - interest - escrow
      recorded = interest.find { |row| row.loan_kind == "interest" }
      {
        month: month,
        balance: rows.select { |row| row.date <= month.end_of_month }.sum { |row| row.amount.to_i },
        payments: payments.map { |row| { amount: row.amount.to_i, source: row.transfer_account&.name, date: row.date } },
        interest: interest.empty? ? nil : { amount: interest.sum { |row| row.amount.to_i }, status: recorded ? "Edited on #{recorded.date.strftime('%B %-d')}" : "Estimated" },
        escrow: escrow.empty? ? nil : escrow.sum { |row| row.amount.to_i },
        # [reference, captured 2026-12-02] an adjustment's Other Activity row
        # opens the Edit Balance Adjustment dialog; adjustment rows carry the
        # edit target. [engineering] other rows stay plain text (uncaptured).
        other: other.map { |row| { amount: row.amount.to_i, label: row.memo.presence || row.payee&.name || "Balance adjustment", date: row.date, public_id: (row.public_id if row.balance_adjustment?) } }
      }
    end
  end
end
