require "test_helper"
require_relative "../../script/ynab_parity/histories"

# Keeps the reference model in script/ynab_parity honest (#418): each test
# rebuilds the plan of one recorded scenario and compares the model with the
# values YNAB calculated in that fixture. It does not test Budgetify itself;
# script/ynab_parity/replay.rb does that.
class YnabParityModelTest < ActiveSupport::TestCase
  Account = YnabParity::Account
  Row = YnabParity::Row
  MONTHS = %w[2026-12 2027-01].freeze
  ACCOUNTS = [ Account.new(:checking, :cash), Account.new(:visa, :card), Account.new(:mastercard, :card), Account.new(:loan, :off_budget) ].freeze
  OPENING = Row.new(:checking, :income, "2026-12-01", 1_000_000)

  # YNAB's available_to_budget per month, from the last calculation in the fixture.
  def recorded_ready_to_assign(path)
    found = {}
    collect = lambda do |node|
      case node
      when Hash
        found[node["id"][/\d{4}-\d\d/]] = node["available_to_budget"] if node["id"].to_s.start_with?("mbc/") && node.key?("available_to_budget")
        node.each_value(&collect)
      when Array then node.each(&collect)
      end
    end
    collect.call(JSON.parse(Rails.root.join("fixtures/undocumented", path).read).values_at("response", "other_exchanges"))
    found.slice(*MONTHS)
  end

  def solve(rows, assigned: {}, categories: [])
    assigned = assigned.to_h { |category, amount| [ [ category, "2026-12" ], amount ] }
    YnabParity::Model.new(YnabParity::Plan.new(ACCOUNTS, categories, assigned, [ OPENING, *rows ]), MONTHS).results
  end

  def assert_recorded(path, results)
    recorded = recorded_ready_to_assign(path)
    assert_equal MONTHS, recorded.keys.sort, "the fixture must hold both months"
    assert_equal recorded, results.transform_values(&:ready_to_assign)
  end

  test "[reference] mixed cash and card overspending" do
    rows = [
      Row.new(:checking, :groceries, "2026-12-14", -80_000), Row.new(:visa, :dining, "2026-12-14", -60_000),
      Row.new(:checking, :entertainment, "2026-12-14", -30_000), Row.new(:visa, :entertainment, "2026-12-14", -25_000)
    ]
    [ rows, rows.reverse ].each do |order|
      results = solve(order, assigned: { groceries: 50_000, entertainment: 20_000 }, categories: %i[groceries dining entertainment])
      assert_recorded "month_rollover/preview/mixed_overspending.json", results
      assert_equal 0, results["2026-12"].payments[:visa][:available]
      assert_equal(-35_000, results["2026-12"].categories[:entertainment][:available])
      assert_equal 0, results["2027-01"].categories[:entertainment][:available]
    end
  end

  test "[reference] uncategorized cash spending, with an inflow to Ready to Assign" do
    rows = [ Row.new(:checking, nil, "2026-12-14", -12_500), Row.new(:checking, nil, "2026-12-15", -4_250), Row.new(:checking, :income, "2026-12-15", 7_000) ]
    assert_recorded "register/file_import/csv_import.json", solve(rows)
  end

  test "[reference] uncategorized transfers to a loan" do
    rows = [ -500_000, -2_080 ].flat_map { |amount| [ Row.new(:checking, nil, "2026-12-14", amount, :loan), Row.new(:loan, nil, "2026-12-14", -amount, :checking) ] }
    assert_recorded "loans/payoff/transfer_full_balance.json", solve(rows)
  end

  test "[reference] a card inflow to Ready to Assign that only pays down debt" do
    rows = [ Row.new(:visa, nil, "2026-12-14", -100_000), Row.new(:visa, :income, "2026-12-14", 100_000) ]
    assert_recorded "accounts/change_balance/line_of_credit_to_zero.json", solve(rows)
  end

  test "the generated histories are complete, distinct and never take a card above zero" do
    histories = YnabParity::Histories.all
    assert_equal 2_982, histories.size
    assert_equal histories.size, histories.map(&:label).uniq.size
    histories.each do |history|
      balances = Hash.new(0)
      history.plan.rows.each do |row|
        balances[row.account] += row.amount
        assert_operator balances[row.account], :<=, 0, history.label unless row.account == :checking
      end
    end
  end
end
