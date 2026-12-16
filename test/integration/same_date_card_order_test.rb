require "test_helper"

# Which card a category funds first when it has purchases on two cards on the
# same date and not enough money for both (#404). Amounts are read from the
# recordings under fixtures/undocumented/month_rollover/preview/. And the order
# of one card's inflows and outflows on one date, which decides how each row
# is divided into debt and cash (#440).
class SameDateCardOrderTest < ActiveSupport::TestCase
  DEC = Date.new(2026, 12, 1)
  PURCHASE_DATE = Date.new(2026, 12, 11)
  FIXTURES = %w[same_date_multi_card same_date_multi_card_reverse_entry].freeze
  LOW = "00000000-0000-4000-8000-000000000001"
  HIGH = "ffffffff-ffff-4fff-8fff-fffffffffff2"

  setup do
    travel_to Time.zone.local(2026, 12, 15, 12)
    @user = User.create!(email_address: "card-order@example.com", password: "password123")
    @plan = PlanLifecycle.create_plan(@user, name: "Card order")
    group = @plan.category_groups.create!(name: "Order test")
    @phone = group.categories.create!(budget: @plan, name: "Phone test")
    @checking = open_account "Checking", "checking", 1_000_000
    @visa = open_account "Visa", "creditCard", 0
    @mastercard = open_account "Mastercard", "creditCard", 0
    assign 30_000
  end

  # [reference] YNAB funded Mastercard 20 and Visa 10 with either card entered
  # first. That the lower id is the one funded in full is [inferred].
  FIXTURES.each do |fixture|
    [ %i[visa mastercard], %i[mastercard visa] ].each do |entry_order|
      test "#{fixture}: the recorded split, #{entry_order.first} entered first" do
        buy_in_order entry_order, mastercard: LOW, visa: HIGH
        assert_equal recorded(fixture), funded
        assert_money_kept
      end

      test "#{fixture}: the lower id is funded first whichever card has it, #{entry_order.first} entered first" do
        buy_in_order entry_order, visa: LOW, mastercard: HIGH
        swapped = recorded(fixture)
        assert_equal({ visa: swapped[:mastercard], mastercard: swapped[:visa] }, funded)
        assert_money_kept
      end
    end
  end

  test "the total funded is the category's money, whatever the order" do
    [ { visa: LOW, mastercard: HIGH }, { visa: HIGH, mastercard: LOW } ].each do |ids|
      ActiveRecord::Base.transaction(requires_new: true) do
        buy_in_order %i[visa mastercard], **ids
        assert_equal [ 30_000, 40_000 ].min, funded.values.sum
        raise ActiveRecord::Rollback
      end
    end
    assign 100_000
    buy_in_order %i[visa mastercard], visa: LOW, mastercard: HIGH
    assert_equal 40_000, funded.values.sum
    assert_money_kept
  end

  # #57 MONEY-01.
  test "different dates still go earliest first, whatever the ids" do
    buy @mastercard, LOW, date: PURCHASE_DATE
    buy @visa, HIGH, date: PURCHASE_DATE - 1
    assert_equal({ visa: 20_000, mastercard: 10_000 }, funded)
    assert_money_kept
  end

  test "editing a row does not change which card is funded" do
    visa_row = buy(@visa, HIGH, created_at: 2.hours.ago)
    buy @mastercard, LOW
    before = funded
    writer = TransactionWriter.new(@plan)
    writer.update!(visa_row, { "memo" => "edited" }, rebuild_subs: false)
    visa_row.update_columns(created_at: 3.hours.ago, updated_at: Time.current)
    assert_equal before, funded
    assert_equal({ visa: 10_000, mastercard: 20_000 }, funded)
    assert_money_kept
  end

  # [inferred] A split's lines share their transaction's place in the order.
  test "a split is ordered by its transaction's id, not by when its lines were made" do
    split = write(@mastercard, -20_000, "subtransactions" => [
      { "amount" => -12_000, "category_id" => @phone.public_id },
      { "amount" => -8_000, "category_id" => @phone.public_id }
    ])
    split.update_columns(public_id: LOW)
    split.sub_transactions.update_all(created_at: 1.hour.from_now)
    buy @visa, HIGH, created_at: 1.hour.ago
    assert_equal({ visa: 10_000, mastercard: 20_000 }, funded)
    assert_money_kept
  end

  test "a split on the higher id waits for the whole of the lower one" do
    split = write(@mastercard, -20_000, "subtransactions" => [
      { "amount" => -12_000, "category_id" => @phone.public_id },
      { "amount" => -8_000, "category_id" => @phone.public_id }
    ])
    split.update_columns(public_id: HIGH, created_at: 1.hour.ago)
    split.sub_transactions.update_all(created_at: 1.hour.ago)
    buy @visa, LOW
    assert_equal({ visa: 20_000, mastercard: 10_000 }, funded)
    assert_money_kept
  end

  # #440: the issue's example. [engineering] outflows are walked before
  # inflows, so the payment pays off the Visa purchase however it was entered.
  [ %i[payment purchase], %i[purchase payment] ].each do |entry_order|
    test "a payment and a purchase on one card and date give one plan, #{entry_order.first} entered first" do
      buy @mastercard, LOW
      entry_order.each { |kind| kind == :payment ? pay(@visa, 20_000) : buy(@visa, HIGH) }
      assert_equal({ visa: -10_000, mastercard: 20_000 }, funded)
      assert_equal 970_000, ready
      assert_money_kept
    end
  end

  # [reference] Both rows have cash_amount 0, and the refund's id is the lower
  # one. That outflows are walked first, rather than entry order, is
  # [engineering].
  [ %i[purchase refund], %i[refund purchase] ].each do |entry_order|
    test "december.json: a purchase and an equal refund on a card at 0 are both debt, #{entry_order.first} entered first" do
      recorded_rows = recorded_pair
      rows = entry_order.to_h do |kind|
        record = recorded_rows.fetch(kind)
        [ kind, write(@visa, record["amount"], "category_id" => @phone.public_id) ]
      end
      rows[:refund].update_columns(public_id: LOW)
      rows[:purchase].update_columns(public_id: HIGH)
      ledger = CreditCardLedger.new(@plan)
      rows.each do |kind, row|
        record = recorded_rows.fetch(kind)
        assert_equal 0, record["cash_amount"]
        assert_equal record["credit_amount"], ledger.credit_amount(row), kind
      end
      assert_money_kept
    end
  end

  test "same-date outflows on one card are walked in order of public id" do
    card = open_account "Prepaid", "creditCard", 20_000
    card.transactions.update_all(date: PURCHASE_DATE - 1)
    later = buy(card, HIGH, created_at: 2.hours.ago)
    first = buy(card, LOW, created_at: 1.hour.ago)
    ledger = CreditCardLedger.new(@plan)
    assert_equal [ 0, -20_000 ], [ first, later ].map { |row| ledger.credit_amount(row) }
  end

  test "a starting balance leads the other rows of its date" do
    card = open_account "Prepaid", "creditCard", 20_000
    opening = card.transactions.sole
    opening.update_columns(date: PURCHASE_DATE, public_id: HIGH)
    purchase = buy(card, LOW)
    assert_equal 0, CreditCardLedger.new(@plan).credit_amount(purchase)
  end

  test "an edit, a delete, Undo and Redo keep the order" do
    history = UndoHistory.new(user: @user, budget: @plan, session_key: "s1", token: "tok")
    writer = TransactionWriter.new(@plan, history: history)
    buy @mastercard, LOW
    payment_row = pay(@visa, 20_000)
    purchase = buy(@visa, HIGH)
    expected = { visa: -10_000, mastercard: 20_000 }
    assert_equal expected, funded

    Transaction.transaction { writer.update!(purchase.reload, { "memo" => "edited", "category_id" => @phone.public_id }, rebuild_subs: false) }
    assert_equal expected, funded
    history.undo!
    assert_equal expected, funded
    history.redo!
    assert_equal expected, funded

    Transaction.transaction { writer.destroy!(payment_row.reload) }
    assert_not_equal expected, funded
    assert_money_kept
    history.undo!
    assert_equal expected, funded
    assert_equal 970_000, ready
    assert_money_kept
    history.redo!
    assert_not_equal expected, funded
    assert_money_kept
  end

  private
    def pay(card, amount)
      write card, amount, "payee_name" => nil, "payee_id" => @checking.reload.transfer_payee.public_id
    end

    def ready
      MonthSerializer.summary_as_json(@plan.reload, DEC).fetch(:to_be_budgeted)
    end

    # The 100.00 purchase and the 100.00 refund of one card on December 14.
    def recorded_pair
      found = {}
      collect = lambda do |node|
        case node
        when Hash
          found[node["id"]] = node if node.key?("cash_amount") && node["id"]
          node.each_value(&collect)
        when Array then node.each(&collect)
        end
      end
      collect.call(JSON.parse(Rails.root.join("fixtures/undocumented/month_rollover/before_boundary/december.json").read))
      { purchase: found.fetch("transaction_13"), refund: found.fetch("transaction_group_18") }
    end

    def open_account(name, type, balance)
      Account.open!(budget: @plan, attributes: { "name" => name, "type" => type, "balance" => balance })
    end

    def assign(amount)
      MonthAssignment.set!(budget: @plan, category: @phone, month: DEC, amount: amount, user: @user)
    end

    def write(account, amount, attributes)
      writer = TransactionWriter.new(@plan)
      writer.persist_new!(writer.build({ "account_id" => account.reload.public_id, "date" => PURCHASE_DATE.iso8601,
        "amount" => amount, "payee_name" => "Test store", "cleared" => "uncleared" }.merge(attributes)))
    end

    def buy(card, public_id, date: PURCHASE_DATE, created_at: Time.current)
      row = write(card, -20_000, "date" => date.iso8601, "category_id" => @phone.public_id)
      row.update_columns(public_id: public_id, created_at: created_at)
      row
    end

    # Enters the purchases in the given order, a minute apart.
    def buy_in_order(order, **ids)
      order.each_with_index do |name, index|
        buy instance_variable_get("@#{name}"), ids.fetch(name), created_at: (10 - index).minutes.ago
      end
    end

    def funded
      { visa: payment(@visa), mastercard: payment(@mastercard) }
    end

    def payment(card)
      CategorySerializer.as_json(Category.find(card.reload.payment_category.id), month: DEC).fetch(:balance)
    end

    # The December payment-category balances YNAB calculated: category_15 is
    # Visa's and category_16 is Mastercard's.
    def recorded(fixture)
      found = {}
      collect = lambda do |node|
        case node
        when Hash
          found[node["id"]] = node["balance"] if node["id"].to_s.start_with?("mcbc/2026-12/") && node.key?("balance")
          node.each_value(&collect)
        when Array then node.each(&collect)
        end
      end
      collect.call(JSON.parse(Rails.root.join("fixtures/undocumented/month_rollover/preview/#{fixture}.json").read).values_at("response", "other_exchanges"))
      { visa: found.fetch("mcbc/2026-12/category_15"), mastercard: found.fetch("mcbc/2026-12/category_16") }
    end

    # Ready to Assign plus all categories plus payment categories equals cash
    # plus card balances above zero. An overspent category's uncovered card
    # spending is already negative in its available and was also withheld from
    # the payment categories, so it is added back once.
    def assert_money_kept
      ready = MonthSerializer.summary_as_json(@plan.reload, DEC).fetch(:to_be_budgeted)
      available = CategorySerializer.as_json(Category.find(@phone.id), month: DEC).fetch(:balance)
      cards = [ @visa, @mastercard ].map(&:reload)
      uncovered = [ -available, 0 ].max
      cash = @checking.reload.balance + cards.sum { |card| [ card.balance, 0 ].max }
      assert_equal cash, ready + available + funded.values.sum + uncovered
    end
end
