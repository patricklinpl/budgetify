require "test_helper"

# Relative wording for the reconciled headline (#63 REC-06). Observed phrases:
# "a few seconds ago", "a minute ago", "4 days ago"; thresholds between them
# are [engineering].
class ReconciliationHelperTest < ActionView::TestCase
  include ReconciliationHelper

  NOW = Time.utc(2026, 12, 14, 12, 0, 0)

  def words(seconds) = reconciled_ago_words(NOW - seconds, now: NOW)

  test "observed phrases and the scale between them" do
    assert_equal "a few seconds", words(0)
    assert_equal "a few seconds", words(44)
    assert_equal "a minute", words(45)
    assert_equal "a minute", words(89)
    assert_equal "2 minutes", words(90)
    assert_equal "44 minutes", words(44 * 60)
    assert_equal "an hour", words(45 * 60)
    assert_equal "2 hours", words(90 * 60)
    assert_equal "21 hours", words(21 * 3600)
    assert_equal "a day", words(22 * 3600)
    assert_equal "2 days", words(36 * 3600)
    assert_equal "4 days", words(4 * 86_400)
    assert_equal "25 days", words(25 * 86_400)
    assert_equal "a month", words(26 * 86_400)
    assert_equal "2 months", words(45 * 86_400)
    assert_equal "10 months", words(319 * 86_400)
    assert_equal "a year", words(320 * 86_400)
    assert_equal "2 years", words(548 * 86_400)
  end

  test "a time ahead of the clock reads as a few seconds" do
    assert_equal "a few seconds", reconciled_ago_words(NOW + 30, now: NOW)
  end

  test "status text" do
    assert_equal "Not Yet Reconciled", reconciled_status_text(Account.new)
    assert_equal "Reconciled 4 days ago", reconciled_status_text(Account.new(last_reconciled_at: NOW - 4.days), now: NOW)
  end
end
