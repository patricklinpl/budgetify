require "test_helper"

# #66 LOAN-02: the closed-form payoff projection against every oracle point
# captured from YNAB's own simulator (live 2026-11-30 and the 2026-11-23
# audit). Synthetic figures; each expectation is a value the reference
# simulator displayed.
class LoanPayoffTest < ActiveSupport::TestCase
  test "9750 at 6% matches the live simulator at five payment levels" do
    t = 9_750_000
    # The interest figures are all live-oracle values; the payments counts
    # at 350/500/1000 were not read off the simulator and come from the
    # formula itself (counts at 300 and 400 are oracle-verified: 36 and 27).
    {
      300_000 => [ 916_619, 36 ],
      350_000 => [ 775_714, 31 ],
      400_000 => [ 673_278, 27 ],
      500_000 => [ 534_284, 21 ],
      1_000_000 => [ 270_642, 11 ]
    }.each do |payment, (interest, count)|
      result = LoanPayoff.project(principal: t, rate_percent: 6, payment: payment)
      assert_equal :paid_off, result.status
      assert_equal interest, result.interest_accrued, "interest at #{payment}"
      assert_equal count, result.payments_remaining, "payments at #{payment}"
      assert_equal t + interest, result.total_payment, "total at #{payment}"
    end
  end

  test "10000 at 6% matches the audit oracle (LOAN-02 acceptance)" do
    at300 = LoanPayoff.project(principal: 10_000_000, rate_percent: 6, payment: 300_000)
    assert_equal 966_619, at300.interest_accrued
    assert_equal 37, at300.payments_remaining
    assert_equal 10_966_619, at300.total_payment

    at400 = LoanPayoff.project(principal: 10_000_000, rate_percent: 6, payment: 400_000)
    assert_equal 709_195, at400.interest_accrued
    assert_equal 27, at400.payments_remaining

    savings = LoanPayoff.savings(neutral: at300, plan: at400)
    assert_equal 257_420, savings[:interest]
    assert_equal 10, savings[:months]
  end

  test "9700 at 6% matches the audit savings figure" do
    neutral = LoanPayoff.project(principal: 9_700_000, rate_percent: 6, payment: 300_000)
    plan = LoanPayoff.project(principal: 9_700_000, rate_percent: 6, payment: 400_000)
    assert_equal 240_580, LoanPayoff.savings(neutral: neutral, plan: plan)[:interest]
  end

  test "9750 at 6% savings between 300 and 400 matches the live simulator" do
    neutral = LoanPayoff.project(principal: 9_750_000, rate_percent: 6, payment: 300_000)
    plan = LoanPayoff.project(principal: 9_750_000, rate_percent: 6, payment: 400_000)
    assert_equal({ interest: 243_340, months: 9 }, LoanPayoff.savings(neutral: neutral, plan: plan))
  end

  test "edge cases from the reference solver" do
    paid = LoanPayoff.project(principal: 0, rate_percent: 6, payment: 300_000)
    assert_equal :paid_off, paid.status
    assert_equal 0, paid.payments_remaining
    assert_equal 0, paid.interest_accrued

    # payment covers balance plus first interest: a single payment
    one = LoanPayoff.project(principal: 10_000_000, rate_percent: 6, payment: 10_050_000)
    assert_equal 1, one.payments_remaining
    assert_equal 50_000, one.interest_accrued

    # zero rate is a straight division with no interest
    free = LoanPayoff.project(principal: 10_000_000, rate_percent: 0, payment: 400_000)
    assert_equal 25, free.payments_remaining
    assert_equal 0, free.interest_accrued

    # payment exactly covering the first interest never reduces the balance
    constant = LoanPayoff.project(principal: 10_000_000, rate_percent: 6, payment: 50_000)
    assert_equal :constant, constant.status

    # below the first interest the balance grows forever
    infinite = LoanPayoff.project(principal: 10_000_000, rate_percent: 6, payment: 49_999)
    assert_equal :infinite, infinite.status
  end

  test "a net payment of zero or less never pays off, even at a zero rate" do
    # [engineering] the escrow-eats-payment corner: at a zero rate the old
    # guard divided by the net payment (Infinity/negative counts, a 500 on
    # the edit page); the net is guarded before the division.
    assert_equal :infinite, LoanPayoff.project(principal: 10_000_000, rate_percent: 0, payment: 0).status
    assert_equal :infinite, LoanPayoff.project(principal: 10_000_000, rate_percent: 0, payment: -20_000).status
    # a net payment that is positive still pays off by straight division
    free = LoanPayoff.project(principal: 10_000_000, rate_percent: 0, payment: 50_000)
    assert_equal :paid_off, free.status
    assert_equal 200, free.payments_remaining
  end

  test "payoff month starts from the month after the current period" do
    result = LoanPayoff.project(principal: 10_000_000, rate_percent: 6, payment: 300_000)
    first = Date.new(2026, 12, 1)
    assert_equal Date.new(2029, 12, 1), result.payoff_month(first)
  end

  test "time span formatting" do
    assert_equal "3 years", LoanPayoff.time_span(36)
    assert_equal "9 months", LoanPayoff.time_span(9)
    assert_equal "1 month", LoanPayoff.time_span(1)
    assert_equal "1 year", LoanPayoff.time_span(12)
  end
end

# #66 LOAN-08 Slice D: the payoff-date inverse (payment_for_months) and the
# editor's Time Remaining phrasing (editor_time_span), against the Debt
# Payment Target editor capture (live 2026-12-01, test plan, restored).
class LoanPayoffSliceDTest < ActiveSupport::TestCase
  test "payment_for_months inverts the closed form at the captured oracle points [reference]" do
    # 9750 @ 6%, first payment Dec 2026: Jun 2029 is 31 payments away and
    # the editor solved $340.31; Dec 2028 is 25 away and solved $415.86.
    assert_equal 340_310, LoanPayoff.payment_for_months(principal: 9_750_000, rate_percent: 6, months: 31)
    assert_equal 415_860, LoanPayoff.payment_for_months(principal: 9_750_000, rate_percent: 6, months: 25)
  end

  test "the solved payment projects forward to the captured totals [reference]" do
    first = Date.new(2026, 12, 1)

    jun = LoanPayoff.project(principal: 9_750_000, rate_percent: 6, payment: 340_310)
    assert_equal :paid_off, jun.status
    assert_equal 31, jun.payments_remaining
    assert_equal Date.new(2029, 6, 1), jun.payoff_month(first)
    assert_equal 799_430, jun.interest_accrued
    assert_equal 10_549_430, jun.total_payment

    dec = LoanPayoff.project(principal: 9_750_000, rate_percent: 6, payment: 415_860)
    assert_equal 25, dec.payments_remaining
    assert_equal Date.new(2028, 12, 1), dec.payoff_month(first)
    # The editor showed $646.38 and $10,396.38; the closed form lands a
    # half-cent below on the exact milliunit and rounds to the same display.
    assert_equal 646_383, dec.interest_accrued
    assert_equal 10_396_383, dec.total_payment
  end

  test "payment_for_months at a zero rate divides straight [engineering]" do
    assert_equal 100_000, LoanPayoff.payment_for_months(principal: 1_200_000, rate_percent: 0, months: 12)
    # straight division can land under the cent; it still rounds up
    assert_equal 83_340, LoanPayoff.payment_for_months(principal: 1_000_000, rate_percent: 0, months: 12)
  end

  test "payment_for_months guards a non-positive principal or count [engineering]" do
    assert_equal 0, LoanPayoff.payment_for_months(principal: 0, rate_percent: 6, months: 31)
    assert_equal 0, LoanPayoff.payment_for_months(principal: -5_000, rate_percent: 6, months: 31)
    assert_equal 0, LoanPayoff.payment_for_months(principal: 9_750_000, rate_percent: 6, months: 0)
    assert_equal 0, LoanPayoff.payment_for_months(principal: 9_750_000, rate_percent: 6, months: -3)
  end

  test "editor_time_span phrases the summary Time Remaining [reference]" do
    # Captured 2026-12-01: whole years "2 years" (Dec 2028), mixed "2 yrs,
    # 6 mos" (Jun 2029) and "2 yrs, 2 mos" ($400 -> Feb 2029). Months count
    # excludes the first payment month (31 payments -> 30 remaining).
    assert_equal "2 years", LoanPayoff.editor_time_span(24)
    assert_equal "2 yrs, 6 mos", LoanPayoff.editor_time_span(30)
    assert_equal "2 yrs, 2 mos", LoanPayoff.editor_time_span(26)
    assert_equal "1 year", LoanPayoff.editor_time_span(12)
    # [engineering] singulars and under-a-year spans are unobserved and
    # follow the same pattern.
    assert_equal "1 yr, 1 mo", LoanPayoff.editor_time_span(13)
    assert_equal "1 yr, 11 mos", LoanPayoff.editor_time_span(23)
    assert_equal "11 mos", LoanPayoff.editor_time_span(11)
    assert_equal "1 mo", LoanPayoff.editor_time_span(1)
    assert_equal "0 mos", LoanPayoff.editor_time_span(0)
  end

  # #66 LOAN-08: the never-state warning rule captured 2026-12-01.
  test "exact_month_interest is the exact unrounded interest in milliunits [reference]" do
    # 9750 @ 6% -> $48.75 exactly; 9750 @ 7% -> $56.875 exactly.
    assert_equal 48_750, LoanPayoff.exact_month_interest(9_750_000, 6)
    assert_equal 56_875, LoanPayoff.exact_month_interest(9_750_000, 7)
    assert_equal 50_000, LoanPayoff.exact_month_interest(10_000_000, 6)
  end

  test "the warning figure is the exact interest rounded up to the cent plus one cent [reference]" do
    # Captured 2026-12-01: $48.76 at 9750 @ 6% (exact $48.75) and $56.89
    # at 9750 @ 7% (exact $56.875) - this settles the earlier one-cent
    # deviation note.
    assert_equal 48_760, LoanPayoff.warning_figure(9_750_000, 6)
    assert_equal 56_890, LoanPayoff.warning_figure(9_750_000, 7)
    assert_equal 50_010, LoanPayoff.warning_figure(10_000_000, 6)
    assert_equal 48_510, LoanPayoff.warning_figure(9_700_000, 6)
  end

  test "the warning threshold is the exact unrounded interest, equality inclusive [reference]" do
    # Captured 2026-12-01: at 9750 @ 7% (exact $56.875) a payment of
    # 56.87 warns while 56.88 and 56.89 project; at 9750 @ 6% (exact
    # $48.75) 48.75 warns while 48.76 projects.
    assert LoanPayoff.warning_threshold?(principal: 9_750_000, rate_percent: 7, payment: 56_870)
    assert_not LoanPayoff.warning_threshold?(principal: 9_750_000, rate_percent: 7, payment: 56_880)
    assert_not LoanPayoff.warning_threshold?(principal: 9_750_000, rate_percent: 7, payment: 56_890)
    assert LoanPayoff.warning_threshold?(principal: 9_750_000, rate_percent: 6, payment: 48_750)
    assert_not LoanPayoff.warning_threshold?(principal: 9_750_000, rate_percent: 6, payment: 48_760)
  end
end
