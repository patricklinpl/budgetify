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

  # [reference] interest savings = the neutral (minimum-payment) plan's
  # interest minus the simulated plan's interest; time savings is the gap
  # between the two payoff months, which with a shared first-payment month
  # is the payments-remaining gap (37 -> 27 is "10 months"; 36 -> 27 is
  # "9 months").
  def self.savings(neutral:, plan:)
    { interest: neutral.interest_accrued - plan.interest_accrued,
      months: neutral.payments_remaining - plan.payments_remaining }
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
