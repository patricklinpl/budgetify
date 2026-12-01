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
    assert_equal 257_424, savings[:interest]
    assert_equal 10, savings[:months]
  end

  test "9700 at 6% matches the audit savings figure" do
    neutral = LoanPayoff.project(principal: 9_700_000, rate_percent: 6, payment: 300_000)
    plan = LoanPayoff.project(principal: 9_700_000, rate_percent: 6, payment: 400_000)
    assert_equal 240_582, LoanPayoff.savings(neutral: neutral, plan: plan)[:interest]
  end

  test "9750 at 6% savings between 300 and 400 matches the live simulator" do
    neutral = LoanPayoff.project(principal: 9_750_000, rate_percent: 6, payment: 300_000)
    plan = LoanPayoff.project(principal: 9_750_000, rate_percent: 6, payment: 400_000)
    assert_equal({ interest: 243_341, months: 9 }, LoanPayoff.savings(neutral: neutral, plan: plan))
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
