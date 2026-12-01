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
    {
      principal: [ -account.balance, 0 ].max,
      rate: account.interest_rate,
      minimum: account.minimum_payment,
      escrow: account.escrow.to_i,
      target: target.positive? ? target : nil,
      payment: target.positive? ? target : account.minimum_payment,
      first_payment_month: loan_first_payment_month(account),
      extra_month_label: Date.current.strftime("%b")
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
    never_pays = projected.status != :paid_off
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
      monthly_interest: LoanPayoff.cent((principal * account.interest_rate.to_f / 100 / 12).round),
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
  # Target is below the estimated monthly interest carries a persistent
  # warning on the account page: "We estimate the interest charges for
  # this loan will be greater than your monthly target. Increase your
  # target to at least $X, or to the account minimum of $Y". X is the
  # month-start-balance interest estimate; the capture showed $48.76 where
  # that formula yields $48.75 (9750 @ 6%), a one-cent deviation pending
  # the next capture session [engineering]. The equality case is
  # unobserved; only a strictly-greater estimate warns [engineering].
  def loan_below_interest_warning(account, fmt)
    return nil unless account.loan? && !account.closed? && account.interest_rate && account.minimum_payment

    category = account.paired_category
    return nil unless category && MonthlyTarget.debt?(category)

    estimate = account.estimated_month_interest(Date.current)
    return nil unless estimate > category.goal_target.to_i

    "We estimate the interest charges for this loan will be greater than your monthly target. "       "Increase your target to at least #{money_with_exact(fmt, estimate)}, "       "or to the account minimum of #{money_with_exact(fmt, account.minimum_payment)}"
  end
end
