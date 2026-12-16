require "test_helper"

# #61 SCHED-03: next date after a twiceAMonth schedule is entered. The 14 input
# and next dates are the audit's table. Feb 15 -> Feb 28 is also an observed
# persisted vector (SCHED-BOUNDARY-02, [reference T]); the rest are the audit's
# client-helper vectors ([reference C], not persisted-end-to-end verified).
class ScheduledTransactionNextDateTest < ActiveSupport::TestCase
  VECTORS = {
    "2026-12-05" => "2026-12-20", "2026-12-15" => "2026-12-30",
    "2026-12-16" => "2027-01-01", "2026-12-20" => "2027-01-05",
    "2026-12-28" => "2027-01-13", "2026-12-30" => "2027-01-15",
    "2026-12-31" => "2027-01-16", "2027-02-01" => "2027-02-16",
    "2027-02-14" => "2027-02-28", "2027-02-15" => "2027-02-28",
    "2027-02-16" => "2027-03-01", "2027-02-28" => "2027-03-13",
    "2028-02-15" => "2028-02-29", "2028-02-29" => "2028-03-14"
  }.freeze

  VECTORS.each do |from, to|
    test "twiceAMonth #{from} advances to #{to} [reference]" do
      assert_equal Date.parse(to), ScheduledTransaction.next_twice_a_month(Date.parse(from))
    end
  end

  test "twiceAMonth is not a constant 15-day step [reference]" do
    assert_not_equal Date.new(2027, 2, 15) + 15, ScheduledTransaction.next_twice_a_month(Date.new(2027, 2, 15))
    assert_not_equal Date.new(2026, 12, 16) + 15, ScheduledTransaction.next_twice_a_month(Date.new(2026, 12, 16))
  end

  test "step_after re-anchors a saved twiceAMonth schedule after its date_next drifted [engineering]" do
    first = Date.new(2027, 1, 31)
    assert_equal Date.new(2027, 2, 28), ScheduledTransaction.step_after("twiceAMonth", first, Date.new(2027, 2, 16))
    assert_equal Date.new(2027, 3, 16), ScheduledTransaction.step_after("twiceAMonth", first, Date.new(2027, 3, 1))
  end

  test "twiceAMonth slots never coincide in a 28-day February [engineering]" do
    (1..15).each do |anchor|
      first = Date.new(2027, 1, anchor)
      first_half = ScheduledTransaction.occurrence(first, "twiceAMonth", 2)
      second_half = ScheduledTransaction.occurrence(first, "twiceAMonth", 3)
      assert_equal [ anchor, [ anchor + 15, 28 ].min ], [ first_half.day, second_half.day ]
      assert_not_equal first_half, second_half
    end
  end

  test "twiceAMonth occurrences stay anchored for every 2026-2029 start date [inferred]" do
    first = Date.new(2026, 1, 1)
    last_start = Date.new(2029, 12, 31)

    while first <= last_start
      anchor = first.day <= 15 ? first.day : first.day - 15
      dates = (0...48).map { |index| ScheduledTransaction.occurrence(first, "twiceAMonth", index) }
      assert_equal first, dates.first
      dates.each_cons(2) { |before, after| assert_operator after, :>, before }

      by_month = dates.group_by(&:beginning_of_month)
      assert_operator by_month.size, :>=, 24
      by_month.each do |month, month_dates|
        next if month == first.beginning_of_month
        # 48 occurrences can end partway through the final month.
        next if month == dates.last.beginning_of_month && month_dates.size < 2

        assert_equal 2, month_dates.size
        assert_equal [ anchor, [ anchor + 15, month.end_of_month.day ].min ], month_dates.map(&:day)
      end

      first = first.tomorrow
    end
  end
end
