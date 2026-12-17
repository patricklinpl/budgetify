require "test_helper"

# Next month's Ready to Assign: the cash part of category overspending (#395)
# and uncategorized cash spending (#396). Dates follow the recordings under
# fixtures/undocumented/ (December 2026, previewing January 2027).
class NextMonthReadyToAssignTest < ActionDispatch::IntegrationTest
  DEC = Date.new(2026, 12, 1)
  JAN = Date.new(2027, 1, 1)

  setup do
    travel_to Time.zone.local(2026, 12, 15, 12)
    @user = User.create!(email_address: "next-rta@example.com", password: "password123")
    @plan = PlanLifecycle.create_plan(@user, name: "Next month")
    @group = @plan.category_groups.create!(name: "Rollover test")
    @groceries = category("Groceries test")
    @dining = category("Dining test")
    @entertainment = category("Entertainment test")
    @checking = account("Checking", "checking", 1_000_000)
    @visa = account("Visa", "creditCard", 0)
  end

  # [reference: month_rollover/preview/mixed_overspending.json]
  test "mixed overspending fixture: 930 in December, 890 in January, nothing for the card payment" do
    mixed_state
    assert_rta 930_000, 890_000
    assert_equal 0, payment_balance(@visa)
  end

  test "mixed overspending does not depend on entry order or on which row is dated first" do
    [ [ false, 10, 10 ], [ true, 10, 10 ], [ false, 12, 8 ], [ true, 8, 12 ] ].each do |card_first, cash_day, card_day|
      ActiveRecord::Base.transaction(requires_new: true) do
        mixed_state(card_first: card_first, cash_day: cash_day, card_day: card_day)
        assert_rta 930_000, 890_000
        assert_equal 0, payment_balance(@visa)
        raise ActiveRecord::Rollback
      end
    end
  end

  test "the smallest mixed case funds 10 for the card payment" do
    assign @groceries, 40_000
    spend @checking, @groceries, 30_000
    spend @visa, @groceries, 20_000
    assert_rta 960_000, 960_000
    assert_equal 10_000, payment_balance(@visa)
  end

  test "cash-only and card-only overspending are unchanged" do
    assign @groceries, 50_000
    spend @checking, @groceries, 80_000
    assert_rta 950_000, 920_000
    spend @visa, @dining, 60_000
    assert_rta 950_000, 920_000
    assert_equal 0, payment_balance(@visa)
  end

  test "a card refund reduces the net card spending that can be credit overspending" do
    assign @groceries, 20_000
    spend @checking, @groceries, 30_000
    spend @visa, @groceries, 25_000
    spend @visa, @groceries, -10_000
    # Shortfall 25: credit 15 (net card spending), cash 10.
    assert_rta 980_000, 970_000
    assert_equal 0, payment_balance(@visa)
  end

  test "card refunds larger than the card spending leave the shortfall all cash" do
    # November's purchase is funded, so the refund doesn't make the payment category red.
    assign @groceries, 15_000, month: DEC.prev_month
    spend @visa, @groceries, 15_000, date: DEC.prev_month
    spend @checking, @groceries, 30_000
    spend @visa, @groceries, -15_000
    assert_rta 985_000, 970_000
    assert_equal 0, payment_balance(@visa)
  end

  # [reference: month_rollover/preview/same_date_multi_card.json]
  test "two cards in one underfunded category fund only the assigned amount" do
    mastercard = account("Mastercard", "creditCard", 0)
    assign @groceries, 30_000
    spend @visa, @groceries, 20_000
    spend mastercard, @groceries, 20_000
    assert_rta 970_000, 970_000
    assert_equal 30_000, payment_balance(@visa) + payment_balance(mastercard)
  end

  test "credit part plus cash part equals the shortfall" do
    values = [ -50, -30, -20, -10, -1, 0, 1, 10, 20, 30, 50 ]
    (1..60).each do |shortfall|
      values.each do |credit_activity|
        cash, credit = MonthCategory.overspend_split(-shortfall, credit_activity)
        assert_equal shortfall, cash + credit
        assert_operator cash, :>=, 0
        assert_equal [ shortfall, [ -credit_activity, 0 ].max ].min, credit
      end
    end
  end

  test "assigned plus activity is unchanged by the split" do
    mixed_state
    row = @entertainment.month_categories.find_by!(month: DEC)
    assert_equal(-35_000, row.budgeted + row.activity)
    assert_equal(-35_000, MonthCategory.overspend_split(-35_000, -25_000).sum * -1)
  end

  test "the smallest uncategorized case takes 10 from next month only" do
    spend @checking, nil, 10_000
    assert_rta 1_000_000, 990_000
    assert_equal 990_000, rta(JAN.next_month), "the deduction stays in later months"
  end

  # [reference: loans/payoff/transfer_full_balance.json]
  test "an uncategorized transfer to a loan counts" do
    transfer @checking, account("Car loan", "autoLoan", -500_000), 500_000
    assert_rta 1_000_000, 500_000
  end

  # [reference: loans/payment/escrow_payment.json]
  test "an uncategorized payment on a mortgage with escrow counts once, at the cash amount" do
    mortgage = Account.open!(budget: @plan, attributes: { "name" => "Mortgage", "type" => "mortgage", "balance" => -1_000_000,
      "interest_rate" => 5, "minimum_payment" => 100_000, "escrow" => 20_000 })
    mortgage.record_loan_payment!(from_account: @checking, amount: 120_000, date: Date.current)
    assert_rta 1_000_000, 880_000
  end

  # [reference: register/file_import/csv_import.json] The +7.00 row is Ready
  # to Assign income; the two outflows have no category.
  test "the csv import fixture gives 990.25" do
    csv_rows
    assert_rta 1_007_000, 990_250
  end

  # [reference: register/file_import/qfx_import.json]
  test "the qfx import fixture gives 983.26" do
    csv_rows
    spend @checking, nil, 9_990
    spend @checking, inflow, -3_000
    assert_rta 1_010_000, 983_260
  end

  # [engineering] The recording does not settle an uncategorized net inflow.
  test "a month whose uncategorized net is an inflow changes nothing and offsets no other month" do
    spend @checking, nil, -25_000
    assert_rta 1_000_000, 1_000_000
    spend @checking, nil, 10_000, date: DEC.prev_month
    assert_rta 990_000, 990_000
  end

  test "each month's uncategorized spending is deducted from the months after it" do
    spend @checking, nil, 10_000, date: DEC.prev_month
    spend @checking, nil, 15_000
    assert_rta 990_000, 975_000
  end

  test "categorizing later, editing, uncategorizing and deleting recalculate the deduction" do
    assign @groceries, 10_000
    row = spend(@checking, nil, 10_000)
    assert_rta 990_000, 980_000
    writer = TransactionWriter.new(@plan)
    writer.update!(row, { "category_id" => @groceries.public_id }, rebuild_subs: false)
    assert_rta 990_000, 990_000
    writer.update!(row.reload, { "category_id" => nil }, rebuild_subs: false)
    assert_rta 990_000, 980_000
    writer.update!(row.reload, { "amount" => -25_000 }, rebuild_subs: false)
    assert_rta 990_000, 965_000
    writer.destroy!(row.reload)
    assert_rta 990_000, 990_000
  end

  test "a split counts its uncategorized lines and never its parent" do
    assign @groceries, 30_000
    row = split(@checking, -50_000, [ { "amount" => -30_000, "category_id" => @groceries.public_id }, { "amount" => -20_000 } ])
    assert_rta 970_000, 950_000
    row.sub_transactions.find_by!(category_id: nil).update!(deleted: true)
    assert_rta 970_000, 970_000
  end

  test "a fully uncategorized split is counted once" do
    split @checking, -50_000, [ { "amount" => -30_000 }, { "amount" => -20_000 } ]
    assert_rta 1_000_000, 950_000
  end

  test "a split line that is a transfer follows the transfer rule" do
    savings = account("Savings", "savings", 0)
    loan = account("Car loan", "autoLoan", -500_000)
    row = split(@checking, -50_000, [ { "amount" => -30_000 }, { "amount" => -20_000 } ])
    # Set the transfer targets directly: the writer only creates cash-to-cash split transfers today.
    row.sub_transactions.find_by!(amount: -30_000).update!(transfer_account_id: savings.id)
    row.sub_transactions.find_by!(amount: -20_000).update!(transfer_account_id: loan.id)
    assert_rta 1_000_000, 980_000
  end

  test "transfers between on-budget accounts and card payments are not counted" do
    transfer @checking, account("Savings", "savings", 0), 100_000
    transfer @checking, @visa, 50_000
    # Paying a card with nothing set aside makes its payment category red,
    # which is deducted once through that category, not as uncategorized.
    assert_equal 0, MonthSerializer::Computation.new(@plan, JAN).uncategorized_cash_overspending(JAN)
  end

  test "uncategorized card rows, tracking rows, deleted rows and opening balances are not counted" do
    spend @visa, nil, 40_000
    spend account("Asset", "otherAsset", 100_000), nil, 40_000
    spend(@checking, nil, 40_000).update!(deleted: true)
    account("Overdrawn", "checking", -5_000)
    assert_equal 0, MonthSerializer::Computation.new(@plan, JAN).uncategorized_cash_overspending(JAN)
  end

  test "the deduction uses two grouped reads of transactions however many rows and months there are" do
    count = -> do
      queries = 0
      counter = ->(*, payload) { queries += 1 if payload[:sql].include?("strftime") }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
        ActiveRecord::Base.uncached { MonthSerializer::Computation.new(@plan, JAN).uncategorized_cash_overspending(JAN) }
      end
      queries
    end
    spend @checking, nil, 1_000
    assert_equal 2, count.call
    6.times { |i| spend @checking, nil, 1_000, date: DEC << i }
    assert_equal 2, count.call
  end

  test "the plan page, next month's preview and the v1 API show the same value" do
    mixed_state
    spend @checking, nil, 10_000
    sign_in_as @user
    assert_api_rta DEC, 930_000
    assert_page_rta "$930.00"
    assert_page_rta "$880.00", month: "2027-01"

    # The months endpoint serves January once it has arrived.
    travel_to Time.zone.local(2027, 1, 15, 12)
    sign_in_as @user
    assert_api_rta JAN, 880_000
    assert_page_rta "$880.00"
  end

  # Two overspent months in a row, then a card purchase in the month after, and a
  # card row whose split lines were deleted (#479). Every expected number is worked
  # out by hand, not read from the code under test. Synthetic data. The rules are
  # [reference: month_rollover/preview/mixed_overspending.json] (the cash part of an
  # overspent month comes out of the next month's Ready to Assign, and the category
  # starts again at zero) and [inferred] (card funding order and deleted lines).
  #
  # Ready to Assign: 1,000 income, less 100 and 40 assigned, less the cash shortfalls
  #   Dec 150 - 100 = 50 (taken in Jan) and Jan 30 (taken in Feb; not 80, because the
  #   category restarts at zero).
  #   Dec 1000 - 100 = 900; Jan 900 - 50 = 850; Feb 850 - 40 - 30 = 780.
  # Groceries available: Dec 100 - 150 = -50; Jan 0 - 30 = -30; Feb 0 + 40 - (25 + 10) = 5.
  # Payment available (Feb): the category has 40 and its card spending is 35, so all of
  #   it is funded: Mastercard 10 (a plain row whose old split line was retired, so the
  #   row counts as a whole, not through its deleted line) and Visa 25.
  test "two overspent months, a card purchase after them and a deleted split line" do
    travel_to Time.zone.local(2027, 2, 15, 12)
    jan = Date.new(2027, 1, 1)
    feb = Date.new(2027, 2, 1)
    mastercard = account("Mastercard", "creditCard", 0)
    assign @groceries, 100_000
    spend @checking, @groceries, 150_000, date: Date.new(2026, 12, 10)
    spend @checking, @groceries, 30_000, date: Date.new(2027, 1, 10)
    assign @groceries, 40_000, month: feb
    retired_line spend(mastercard, @groceries, 10_000, date: Date.new(2027, 2, 2)), -10_000
    spend @visa, @groceries, 25_000, date: Date.new(2027, 2, 10)

    assert_equal [ 900_000, 850_000, 780_000 ], [ rta(DEC), rta(jan), rta(feb) ]
    assert_equal [ -50_000, -30_000, 5_000 ], [ DEC, jan, feb ].map { |month| CategorySerializer.as_json(@groceries.reload, month: month).fetch(:balance) }
    assert_equal [ 10_000, 25_000 ], [ mastercard, @visa ].map { |card| CategorySerializer.as_json(card.reload.payment_category, month: feb).fetch(:balance) }
  end

  # activity_dates reads only the card accounts' rows (#479). The result for a card
  # is the same as when it read every row of the plan: the old query is written out
  # here, and the months are listed by hand.
  test "card activity months are the same when only card rows are read" do
    spend @checking, @groceries, 10_000, date: Date.new(2026, 10, 5)
    spend @visa, @groceries, 5_000, date: Date.new(2026, 11, 7)
    spend @visa, nil, 3_000, date: Date.new(2026, 12, 3)
    transfer @checking, @visa, 20_000
    split @visa, -9_000, [ { "amount" => -4_000, "category_id" => @groceries.public_id }, { "amount" => -5_000, "category_id" => @dining.public_id } ]
    funding = CreditCardFunding.new(@plan)

    # Nov (categorized), Dec (the payment transfer and the split); the uncategorized
    # December row and the checking rows add nothing for the card.
    assert_equal [ Date.new(2026, 11, 1), Date.new(2026, 12, 1) ], funding.active_months(@visa.id, upto: DEC).sort

    every_row = Transaction.where(budget_id: @plan.id, deleted: false).pluck(:account_id, :date).group_by(&:first).transform_values { |rows| rows.map(&:last).sort }
    card_rows = funding.send(:activity_dates)
    assert_equal [ @visa.id ], card_rows.keys
    assert_equal every_row[@visa.id], card_rows[@visa.id].map(&:first).sort
  end

  private
    def assert_api_rta(month, milliunits)
      token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
      get "/v1/plans/#{@plan.public_id}/months/#{month.iso8601}", headers: { "Authorization" => "Bearer #{token}" }
      assert_equal milliunits, response.parsed_body.dig("data", "month", "to_be_budgeted")
    end

    def assert_page_rta(text, month: nil)
      get users_budget_path(@plan.public_id, month: month)
      assert_response :success
      assert_includes css_select("body").first.text, text
    end

    def csv_rows
      spend @checking, nil, 12_500
      spend @checking, nil, 4_250
      spend @checking, inflow, -7_000
    end

    def inflow
      @plan.categories.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
    end

    def mixed_state(card_first: false, cash_day: 10, card_day: 10)
      assign @groceries, 50_000
      spend @checking, @groceries, 80_000
      spend @visa, @dining, 60_000
      assign @entertainment, 20_000
      rows = [ [ @checking, 30_000, cash_day ], [ @visa, 25_000, card_day ] ]
      rows.reverse! if card_first
      rows.each { |acct, amount, day| spend acct, @entertainment, amount, date: DEC.change(day: day) }
    end

    def category(name)
      @group.categories.create!(budget: @plan, name: name)
    end

    def account(name, type, balance)
      Account.open!(budget: @plan, attributes: { "name" => name, "type" => type, "balance" => balance })
    end

    def assign(category, amount, month: DEC)
      MonthAssignment.set!(budget: @plan, category: category, month: month, amount: amount, user: @user)
    end

    # `amount` is an outflow; a negative amount is an inflow.
    def spend(account, category, amount, date: Date.current)
      writer = TransactionWriter.new(@plan)
      attributes = { "account_id" => account.public_id, "date" => date.iso8601, "amount" => -amount,
        "payee_name" => "Test store", "cleared" => "uncleared" }
      attributes["category_id"] = category.public_id if category
      writer.persist_new!(writer.build(attributes))
    end

    def split(account, amount, lines)
      writer = TransactionWriter.new(@plan)
      writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601,
        "amount" => amount, "payee_name" => "Split store", "cleared" => "uncleared", "subtransactions" => lines))
    end

    # A line of a split that was undone: kept, marked deleted, and counted nowhere.
    def retired_line(row, amount)
      row.sub_transactions.create!(amount: amount, category: row.category, deleted: true)
    end

    def transfer(from, to, amount)
      writer = TransactionWriter.new(@plan)
      writer.persist_new!(writer.build("account_id" => from.public_id, "date" => Date.current.iso8601,
        "amount" => -amount, "payee_id" => to.transfer_payee.public_id, "cleared" => "uncleared"))
    end

    def rta(month)
      MonthSerializer.summary_as_json(@plan.reload, month).fetch(:to_be_budgeted)
    end

    def assert_rta(december, january)
      assert_equal [ december, january ], [ rta(DEC), rta(JAN) ]
    end

    def payment_balance(card)
      CategorySerializer.as_json(card.reload.payment_category, month: DEC).fetch(:balance)
    end
end
