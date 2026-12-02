require "test_helper"

# #66 LOAN-08 Payoff Date header. Every case is a [reference] reading
# captured 2026-12-02 on one loan (9,750 @ 6%, $400 target, today Dec 2,
# 2026); the rule that ties them together is an [inference].
class LoanPayoffHeaderTest < ActiveSupport::TestCase
  TODAY = Date.new(2026, 12, 2)

  def month(payments, escrow: 0, target: 400_000)
    start = escrow.zero? ? 9_750_000 : 9_800_000
    interest = escrow.zero? ? 48_750 : 49_000
    LoanPayoff.header_month(start_balance: start, interest: interest, rate_percent: 6,
      target: target, escrow: escrow, payments: payments, today: TODAY).strftime("%b %Y")
  end

  # No escrow. Captured: baseline, create 400, create 200, edit 400->450,
  # delete, create 450, edit 400->200, deletes.
  test "no escrow: baseline and payments at or below target stay Feb 2029 [reference]" do
    assert_equal "Feb 2029", month([])
    assert_equal "Feb 2029", month([ 400_000 ])
    assert_equal "Feb 2029", month([ 200_000 ])
  end

  test "no escrow: an actual above target moves the date to Jan 2029 and deleting it moves it back [reference]" do
    assert_equal "Jan 2029", month([ 450_000 ])
    assert_equal "Feb 2029", month([])
  end

  test "no escrow: editing 400 down to 200 does not move the date [reference]" do
    assert_equal "Feb 2029", month([ 400_000 ])
    assert_equal "Feb 2029", month([ 200_000 ])
  end

  # Escrow $50. Captured: baseline Jun, create 400 Jun, edit 400->600 May,
  # fresh create 600 May, create 375 Jun, deletes Jun.
  test "escrow 50: baseline, 400 and 375 stay Jun 2029 [reference]" do
    assert_equal "Jun 2029", month([], escrow: 50_000)
    assert_equal "Jun 2029", month([ 400_000 ], escrow: 50_000)
    assert_equal "Jun 2029", month([ 375_000 ], escrow: 50_000)
  end

  test "escrow 50: 600 moves the date to May 2029 and deleting it returns Jun 2029 [reference]" do
    assert_equal "May 2029", month([ 600_000 ], escrow: 50_000)
    assert_equal "Jun 2029", month([], escrow: 50_000)
  end

  test "a payment that clears the loan puts payoff in the current month [engineering]" do
    assert_equal "Dec 2026", month([ 9_900_000 ])
  end

  test "a target that never covers interest shows no date [engineering]" do
    assert_nil LoanPayoff.header_month(start_balance: 9_750_000, interest: 48_750, rate_percent: 6,
      target: 40_000, escrow: 0, payments: [], today: TODAY)
  end
end
