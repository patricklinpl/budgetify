require "test_helper"

# Every live card row, and every live line of a card split, is divided into a
# debt part and a cash part from the balance before and after it (#399, #433).
# Generated splits, so a new combination cannot create or lose money unseen.
# Synthetic data; no committed fixture records these splits [unverified].
class CardLinePartsTest < ActiveSupport::TestCase
  DEC = Date.new(2026, 12, 1)
  AMOUNTS = [ -60_000, -50_000, 20_000, 50_000, 150_000 ].freeze
  KEYS = %i[groceries fuel inflow].freeze
  BALANCES = [ -100_000, 0, 30_000, 100_000 ].freeze
  LINES = AMOUNTS.product(KEYS).freeze
  SPLITS = (LINES.product(LINES) + LINES.product(LINES, LINES)).freeze
  CASES = BALANCES.product(SPLITS).freeze
  # All 14,400 take minutes, so CI runs a fixed sample of them. The stride is
  # coprime to the 15 kinds of line, so every kind appears in every position.
  SAMPLE = 0.step(CASES.size - 1, 97).map { |index| CASES[index] }.freeze
  # Assigned amounts. Fuel gets little, so the sample has uncovered purchases.
  ASSIGNED = { groceries: 100_000, fuel: 40_000 }.freeze

  setup do
    travel_to Time.zone.local(2026, 12, 15, 12)
    user = User.create!(email_address: "card-lines@example.com", password: "password123")
    @plan = PlanLifecycle.create_plan(user, name: "Card lines")
    group = @plan.category_groups.create!(name: "Line test")
    @categories = {
      groceries: group.categories.create!(budget: @plan, name: "Groceries test"),
      fuel: group.categories.create!(budget: @plan, name: "Fuel test"),
      inflow: @plan.categories.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
    }
    ASSIGNED.each { |key, amount| @categories[key].month_categories.find_or_initialize_by(month: DEC).update!(budgeted: amount) }
    open_account "Checking", "checking", 1_000_000
  end

  # The identity, for one month and one card:
  #
  #   Ready to Assign + every category's available + the payment category
  #     + each category's uncovered card spending
  #   = cash + the card balance, if above zero
  #
  # A line's cash part moves the card balance above zero and stays in its
  # category (or Ready to Assign). Its debt part moves from its category to
  # the payment category, which cancels in the sum. The exception is a
  # category that ends the month overspent: the credit part of its shortfall,
  # min(shortfall, the category's net new debt), is already negative in the
  # category's available and is also withheld from the payment category, so
  # it is added back once. Cash overspending needs no term, because it is
  # deducted from Ready to Assign only in the following month.
  test "generated splits keep the plan's money, and match the same lines as separate rows" do
    SAMPLE.each do |opening, lines|
      label = "card at #{opening / 1000}: #{lines.map { |amount, key| "#{amount / 1000} #{key}" }.join(', ')}"
      split = measure(opening, lines, split: true, label: label)
      rows = measure(opening, lines, split: false, label: label)
      assert_equal rows, split, "split and rows differ, #{label}"

      debt = Hash.new(0)
      balance = opening
      lines.each do |amount, key|
        debt[key] += [ balance + amount, 0 ].min - [ balance, 0 ].min
        balance += amount
      end
      uncovered = ASSIGNED.keys.sum { |key| [ [ -split[key], 0 ].max, [ -debt[key], 0 ].max ].min }
      assert_equal 1_000_000 + [ balance, 0 ].max, split.values.sum + uncovered, "money was lost or created, #{label}"
    end
  end

  private
    def measure(opening, lines, split:, label:)
      result = nil
      ActiveRecord::Base.transaction(requires_new: true) do
        card = travel_to(Time.zone.local(2026, 11, 30, 12)) { open_account "Visa", "creditCard", opening }
        if split
          write card, lines.sum(&:first), "subtransactions" => lines.map { |amount, key| { "amount" => amount, "category_id" => @categories[key].public_id } }
        else
          lines.each { |amount, key| write card, amount, "category_id" => @categories[key].public_id }
        end

        ledger = CreditCardLedger.new(@plan)
        ids = @categories.values_at(*ASSIGNED.keys).map(&:id)
        bulk = ledger.category_credit_activity_for_month(ids, DEC)
        assert_equal ids.map { |id| ledger.category_credit_activity(id, DEC) }, ids.map { |id| bulk[id] }, "single and bulk differ, #{label}"

        payment = @plan.categories.find_by!(payment_account_id: card.id)
        result = { ready: MonthSerializer.new(@plan, DEC).as_json[:to_be_budgeted] }
        ASSIGNED.each_key { |key| result[key] = balance_of(@categories[key]) }
        result[:payment] = balance_of(payment)
        raise ActiveRecord::Rollback
      end
      result
    end

    def balance_of(category)
      CategorySerializer.as_json(category.reload, month: DEC)[:balance]
    end

    def open_account(name, type, balance)
      Account.open!(budget: @plan, attributes: { "name" => name, "type" => type, "balance" => balance })
    end

    def write(account, amount, attributes)
      writer = TransactionWriter.new(@plan)
      writer.persist_new!(writer.build({ "account_id" => account.public_id, "date" => Date.current.iso8601, "amount" => amount, "cleared" => "cleared" }.merge(attributes)))
    end
end
