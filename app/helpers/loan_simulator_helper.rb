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
  def loan_simulator_setup(account)
    return nil unless account.loan? && !account.closed? && account.interest_rate && account.minimum_payment

    paired = account.paired_category
    target = paired && MonthlyTarget.debt?(paired) ? paired.goal_target.to_i : 0
    last_activity = account.transactions.not_deleted.maximum(:date) || Date.current
    first_payment = [ last_activity.next_month.beginning_of_month, Date.current.beginning_of_month ].max
    {
      principal: [ -account.balance, 0 ].max,
      rate: account.interest_rate,
      minimum: account.minimum_payment,
      escrow: account.escrow.to_i,
      target: target.positive? ? target : nil,
      payment: target.positive? ? target : account.minimum_payment,
      first_payment_month: first_payment,
      extra_month_label: Date.current.strftime("%b")
    }
  end
end
