# Payoff simulator math for a loan (#66 LOAN-02).
#
# [reference, 2026-11-30] the projection is YNAB's closed-form
# fractional-count formula, extracted from the payoff simulator solver in
# YNAB's own production web bundle and verified to the cent against the live
# simulator (9750 @ 6%: 300 -> $916.62 / 36 / Nov 2029; 400 -> $673.28 /
# 27 / Feb 2029; savings 243.34 / 9 months) and the audit oracle points
# (10000 @ 6%: 300 -> $966.62 / 37 / Dec 2029; 400 -> $709.20; savings
# 257.42 / 10 months; 9700 savings 240.58):
#
#   c = ln((n - i*e) / (n - t*e)) / ln(1 + e)
#
# with t the principal, n the monthly payment, i the final balance (0 for a
# payoff) and e the monthly rate (APR / 100 / 12). Interest accrued is
# round(c*n - (t - i)) and the total paid is round(c*n), integer milliunits
# rounded half-up (JS Math.round on positive floats). It is NOT an iterated
# amortization schedule; an iterated schedule lands on different cents.
class LoanPayoff
  # One projection. status is :paid_off (the loan pays off;
  # fractional_count is the exact fractional payment count), :constant (the
  # payment exactly covers the first interest: the balance never moves) or
  # :infinite (the payment is below the first interest: the balance grows).
  Result = Struct.new(:status, :fractional_count, :interest_accrued, :payment, keyword_init: true) do
    # [reference] displayed payments remaining is the fractional count
    # rounded up; total remaining to pay is round(n * c) (plan totals in the
    # same bundle).
    def payments_remaining
      fractional_count.ceil
    end

    def total_payment
      (payment * fractional_count).round
    end

    # [reference] payoff month = first-payment month + (N - 1).
    def payoff_month(first_payment_month)
      first_payment_month + (payments_remaining - 1).months
    end
  end

  # principal, payment and interest_accrued are integer milliunits
  # ($1 = 1000); rate_percent is the APR as a number (6 means 6%).
  def self.project(principal:, rate_percent:, payment:)
    t = principal.to_i
    n = payment.to_i
    i = 0
    e = rate_percent.to_f / 100 / 12
    return Result.new(status: :paid_off, fractional_count: 0.0, interest_accrued: 0, payment: n) if t == i

    first_interest = (t * e).round
    return Result.new(status: :paid_off, fractional_count: 1.0, interest_accrued: first_interest, payment: n) if n >= t + first_interest

    # [engineering] a net payment of zero or less (an escrow amount eating
    # the whole payment) never reduces the balance, even at a zero rate -
    # guard before the zero-rate division. At a positive rate the a.negative?
    # branch below already returns :infinite for these.
    return Result.new(status: :infinite, fractional_count: 0.0, interest_accrued: 0, payment: n) if n <= 0

    if e.zero?
      return Result.new(status: :paid_off, fractional_count: (t - i).to_f / n, interest_accrued: 0, payment: n)
    end

    o = n - i * e
    a = n - t * e
    return Result.new(status: :constant, fractional_count: 0.0, interest_accrued: 0, payment: n) if a.zero?
    return Result.new(status: :infinite, fractional_count: 0.0, interest_accrued: 0, payment: n) if a.negative?

    c = Math.log(o / a) / Math.log(1 + e)
    Result.new(status: :paid_off, fractional_count: c, interest_accrued: (c * n - (t - i)).round, payment: n)
  end

  # #66 LOAN-08: the loan page's Payoff Date header.
  #
  # [reference, captured 2026-12-02] 18 readings on one loan (9,750 @ 6%,
  # $400 target, Dec 2026) fit one rule, which stays an [inference]: the
  # projection re-derives on every change; the current month pays
  # max(actual payments this month, scheduled target) with escrow carved
  # off each payment; every later month runs at target minus escrow;
  # interest runs on the running balance. So only an actual above the
  # target moves the date; creates, edits and deletes at or below target
  # do not (no escrow: 450 -> Jan 2029, 400 and 200 -> Feb 2029; escrow
  # $50: 400 and 375 -> Jun 2029, 600 -> May 2029).
  # [engineering] untested cells: a partial payment between 0 and the
  # target (the rule predicts no change), assigned > 0, a month whose
  # interest is already recorded (the estimate is used regardless), and
  # several payments in one month (escrow is carved once per payment).
  #
  # start_balance is the month-start balance (positive, escrow-inclusive),
  # interest the month's estimated interest; all integer milliunits.
  # Returns the payoff month (a Date) or nil when the loan never pays off.
  def self.header_month(start_balance:, interest:, rate_percent:, target:, escrow:, payments:, today:)
    escrow = escrow.to_i
    target_net = target.to_i - escrow
    actual_net = payments.sum - (escrow * payments.size)
    remaining = start_balance.to_i + interest.to_i - [ actual_net, target_net ].max
    return today.beginning_of_month if remaining <= 0

    result = project(principal: remaining, rate_percent: rate_percent, payment: target_net)
    return nil unless result.status == :paid_off

    result.payoff_month(today.beginning_of_month.next_month)
  end

  # The monthly payment that pays the principal off in exactly `months`
  # payments (#66 LOAN-08 Slice D, the Debt Payment Target editor's payoff
  # date). This is the inverse of the closed form above: at i = 0,
  # n = e*t / (1 - (1+e)^-months); at a zero rate, n = t / months.
  # [reference, captured 2026-12-01] the reference editor rounds the solved
  # payment UP to the cent and then projects forward with that rounded
  # payment: 9750 @ 6% solved $340.3046 for Jun 2029 (31 payments from Dec
  # 2026) and showed $340.31 with interest $799.43 and remaining $10,549.43
  # (exactly the forward projection of 340310 milliunits), and $415.8556 for
  # Dec 2028 (25 payments) showed $415.86 with $646.38 / $10,396.38.
  def self.payment_for_months(principal:, rate_percent:, months:)
    t = principal.to_i
    count = months.to_i
    return 0 if t <= 0 || count <= 0

    e = rate_percent.to_f / 100 / 12
    n = if e.zero?
      t.to_f / count
    else
      e * t / (1 - (1 + e)**-count)
    end
    (n / 10.0).ceil * 10
  end

  # [reference, captured 2026-12-01] whole-year spans show as "2 years";
  # mixed spans show as "2 yrs, 6 mos" / "2 yrs, 2 mos". [engineering]
  # singulars ("1 yr, 1 mo") and under-a-year spans ("6 mos") are
  # unobserved and follow the same pattern.
  def self.editor_time_span(months)
    months = months.to_i
    if months >= 12 && (months % 12).zero?
      "#{months / 12} #{(months / 12) == 1 ? "year" : "years"}"
    elsif months >= 12
      years = months / 12
      rest = months % 12
      "#{years} #{years == 1 ? "yr" : "yrs"}, #{rest} #{rest == 1 ? "mo" : "mos"}"
    else
      "#{months} #{months == 1 ? "mo" : "mos"}"
    end
  end

  # [reference] interest savings = the neutral (minimum-payment) plan's
  # interest minus the simulated plan's interest, each plan's interest
  # rounded to the cent BEFORE the difference (captured 2026-12-01:
  # 9750 @ 7% shows $123.61 = $921.04 - $797.43, not the
  # round-after-subtract $123.62; YNAB money has no sub-cent precision).
  # Time savings is the gap between the two payoff months, which with a
  # shared first-payment month is the payments-remaining gap (37 -> 27 is
  # "10 months"; 36 -> 27 is "9 months").
  def self.savings(neutral:, plan:)
    { interest: cent(neutral.interest_accrued) - cent(plan.interest_accrued),
      months: neutral.payments_remaining - plan.payments_remaining }
  end

  # Half-up to the cent (10 milliunits), the codebase's money rounding.
  def self.cent(milliunits)
    (milliunits / 10.0).round * 10
  end

  # #66 LOAN-08: the never-warning's exact monthly interest (balance x
  # rate/12), in milliunits, computed with exact decimal arithmetic and
  # never a float: 0.07 has no exact binary form, and the captured boundary
  # cases sit on the representation error. [reference, captured 2026-12-01]
  # the warning shows when the payment is AT OR BELOW this exact unrounded
  # interest (56.87 warns at 9750 @ 7%; 56.88 and 56.89 do not - payoff
  # Sep 2160 / Dec 2144 - and in the simulator 48.75 never-pays at 6%
  # while 48.76 pays off Oct 2168).
  def self.exact_month_interest(principal, rate_percent)
    BigDecimal(principal.to_i.to_s) * BigDecimal(rate_percent.to_s) / 1200
  end

  # [reference, captured 2026-12-01] the never-warning triggers at or below
  # the exact monthly interest (equality warns: $48.75 at 9750 @ 6%).
  def self.warning_threshold?(principal:, rate_percent:, payment:)
    payment.to_i <= exact_month_interest(principal, rate_percent)
  end

  # [reference, captured 2026-12-01] the figure the warning displays: the
  # exact interest rounded UP to the cent plus one cent - 9750 @ 6% (exact
  # $48.75) shows "$48.76" and 9750 @ 7% (exact $56.875) shows "$56.89";
  # neither naive half-up ($56.88) nor truncation ($56.87) fits both.
  def self.warning_figure(principal, rate_percent)
    (exact_month_interest(principal, rate_percent) / 10).ceil * 10 + 10
  end

  # [engineering] YNAB formats the time blocks as "3 years" (observed at 36
  # months) or "9 months" / "10 months"; the boundary is unobserved, so
  # whole-year spans of a year or more show as years, everything else as
  # months.
  def self.time_span(months)
    if months >= 12 && (months % 12).zero?
      "#{months / 12} #{(months / 12) == 1 ? "year" : "years"}"
    else
      "#{months} #{months == 1 ? "month" : "months"}"
    end
  end
end
