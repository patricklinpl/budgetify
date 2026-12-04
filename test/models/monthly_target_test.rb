require "test_helper"

# #66 LOAN-08 due-day display slice: MonthlyTarget.due_phrase rendering.
# [reference, captured 2026-12-01] unless tagged otherwise.
class MonthlyTargetDuePhraseTest < ActiveSupport::TestCase
  setup do
    @plan = budgets(:one) rescue Budget.create!(user: users(:one), name: "Household")
    @group = @plan.category_groups.create!(name: "Wants")
    @cat = @group.categories.create!(budget: @plan, name: "Loan Cat")
    @loan = @plan.accounts.create!(name: "Loan", type: "autoLoan", interest_rate: 6, minimum_payment: 300_000, paired_category: @cat)
  end

  test "a set due day renders the same ordinal on all three surfaces [reference]" do
    MonthlyTarget.set_debt!(@cat, 400_000, month: Date.new(2026, 12, 1), due_day: 15)
    phrase = MonthlyTarget.due_phrase(@cat.reload, month: Date.new(2026, 12, 1))
    assert_equal "by the 15th", phrase[:row]
    assert_equal "By the 15th of the Month", phrase[:panel]
    assert_equal "by the 15th", phrase[:account]
  end

  test "ordinals render 1st 2nd 3rd 4th 11th 12th 13th 21st 22nd 23rd 31st [reference]" do
    expected = { 1 => "1st", 2 => "2nd", 3 => "3rd", 4 => "4th", 11 => "11th", 12 => "12th",
      13 => "13th", 21 => "21st", 22 => "22nd", 23 => "23rd", 31 => "31st" }
    MonthlyTarget.set_debt!(@cat, 400_000, month: Date.new(2026, 12, 1), due_day: 1)
    expected.each do |day, ordinal|
      @cat.update!(goal_day: day)
      assert_equal "By the #{ordinal} of the Month", MonthlyTarget.due_phrase(@cat, month: Date.new(2026, 12, 1))[:panel], "day #{day}"
    end
  end

  test "a nil due day is End of the Month in words and the viewed month's last day on the row [reference]" do
    MonthlyTarget.set_debt!(@cat, 400_000, month: Date.new(2026, 12, 1))
    phrase = MonthlyTarget.due_phrase(@cat.reload, month: Date.new(2026, 12, 1))
    assert_equal "by the 31st", phrase[:row]
    assert_equal "By the End of the Month", phrase[:panel]
    assert_equal "by the End of the Month", phrase[:account]
  end

  test "the row's concrete day follows the viewed month in 30-day months and February [engineering]" do
    MonthlyTarget.set_debt!(@cat, 400_000, month: Date.new(2026, 12, 1))
    assert_equal "by the 30th", MonthlyTarget.due_phrase(@cat.reload, month: Date.new(2026, 11, 1))[:row]
    assert_equal "by the 28th", MonthlyTarget.due_phrase(@cat, month: Date.new(2026, 2, 1))[:row]
    assert_equal "by the 29th", MonthlyTarget.due_phrase(@cat, month: Date.new(2028, 2, 1))[:row]
  end
end
