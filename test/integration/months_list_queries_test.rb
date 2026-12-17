require "test_helper"

# #452: the months list builds the card ledger, funding and month rows once for
# every month, and a list of categories shares one funding. The number of
# queries does not grow with the number of months or payment categories
# [engineering]. Synthetic data.
class MonthsListQueriesTest < ActiveSupport::TestCase
  setup do
    travel_to Time.zone.local(2026, 12, 15, 12)
    @user = User.create!(email_address: "months-queries@example.com", password: "password123")
  end

  test "the months list uses the same number of queries for 12 and for 60 months" do
    short, short_months = months_of(plan_with(months: 12, cards: 2))
    long, long_months = months_of(plan_with(months: 60, cards: 2))

    assert_equal 12, short_months.size
    assert_equal 60, long_months.size
    assert_equal queries { MonthSerializer.summaries(short, short_months) }, queries { MonthSerializer.summaries(long, long_months) }
  end

  test "the month detail does not grow with the number of payment categories" do
    one, one_months = months_of(plan_with(months: 6, cards: 1))
    five, five_months = months_of(plan_with(months: 6, cards: 5))

    assert_equal queries { MonthSerializer.detail_as_json(one, one_months.last) }, queries { MonthSerializer.detail_as_json(five, five_months.last) }
  end

  test "the list matches each month on its own, in any order, and the stored rows" do
    plan, months = months_of(plan_with(months: 8, cards: 3))
    list = MonthSerializer.summaries(plan, months)

    assert_equal months.map { |month| MonthSerializer.new(plan, month).as_json }, list
    assert_equal list.reverse, MonthSerializer.summaries(plan, months.reverse)
    rows = MonthCategory.joins(:category).where(categories: { budget_id: plan.id })
    months.zip(list).each do |month, summary|
      assert_equal rows.where(categories: { internal: false }, month: month).sum(:budgeted), summary[:budgeted]
      assert_equal rows.where(categories: { internal: false }, month: month).sum(:activity), summary[:activity]
      assert_equal rows.where(categories: { internal: true }, month: month).sum(:activity), summary[:income]
    end
  end

  private
    def months_of(plan)
      months = []
      month = plan.first_month
      while month <= plan.last_month
        months << month
        month = month.next_month
      end
      [ plan, months ]
    end

    def queries
      count = 0
      callback = ->(*, payload) { count += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { yield }
      count
    end

    # A plan `months` months old with a checking account, `cards` cards and a
    # purchase, a refund and a payment on each card in every month.
    def plan_with(months:, cards:)
      plan = PlanLifecycle.create_plan(@user, name: "Queries #{months} #{cards}")
      plan.update_column(:created_at, Time.zone.local(2026, 12, 15, 12) - (months - 1).months)
      group = plan.category_groups.create!(name: "Queries")
      food = group.categories.create!(budget: plan, name: "Food")
      fun = group.categories.create!(budget: plan, name: "Fun")
      opened = Time.zone.local(2026, 12, 15, 12) - (months - 1).months
      checking = travel_to(opened) { Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 5_000_000 }) }
      accounts = Array.new(cards) { |index| travel_to(opened) { Account.open!(budget: plan, attributes: { "name" => "Card #{index}", "type" => "creditCard", "balance" => 0 }) } }
      writer = TransactionWriter.new(plan)
      first = opened.to_date.beginning_of_month
      months.times do |offset|
        month = first >> offset
        accounts.each_with_index do |card, index|
          row = ->(account, day, amount, extra) { writer.persist_new!(writer.build({ "account_id" => account.reload.public_id, "date" => (month + day).iso8601, "amount" => amount, "cleared" => "cleared" }.merge(extra))) }
          row.(card, 2 + index, -40_000 - index * 1_000, { "category_id" => food.public_id })
          row.(card, 9, 5_000, { "category_id" => food.public_id })
          row.(checking, 12, -20_000, { "payee_id" => card.transfer_payee.public_id })
          row.(card, 14, -10_000, { "subtransactions" => [ { "amount" => -6_000, "category_id" => food.public_id }, { "amount" => -4_000, "category_id" => fun.public_id } ] })
        end
        row_month = ->(category, amount) { category.month_categories.find_or_initialize_by(month: month).update!(budgeted: amount) }
        row_month.(food, 100_000)
        row_month.(fun, 20_000)
        plan.categories.not_deleted.where.not(payment_account_id: nil).each { |category| row_month.(category, 10_000) }
      end
      plan.reload
    end
end
