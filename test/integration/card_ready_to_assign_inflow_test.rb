require "test_helper"

# A card row categorized to "Inflow: Ready to Assign" is money to assign only
# for the part that takes the card balance above zero (#399). Synthetic data.
class CardReadyToAssignInflowTest < ActionDispatch::IntegrationTest
  NOV = Date.new(2026, 11, 1)
  DEC = Date.new(2026, 12, 1)
  JAN = Date.new(2027, 1, 1)

  setup do
    travel_to Time.zone.local(2026, 12, 15, 12)
    @user = User.create!(email_address: "card-inflow@example.com", password: "password123")
    @plan = PlanLifecycle.create_plan(@user, name: "Card inflow")
    @inflow = @plan.categories.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
    @group = @plan.category_groups.create!(name: "Inflow test")
    @groceries = @group.categories.create!(budget: @plan, name: "Groceries test")
    @checking = account("Checking", "checking", 1_000_000)
    # Opened in November, so a purchase dated earlier in December follows it.
    travel_to(Time.zone.local(2026, 11, 30, 12)) { @card = account("Visa", "creditCard", -100_000) }
    assert_rta 1_000_000
  end

  # [reference: accounts/change_balance/line_of_credit_to_zero.json]
  test "a line of credit at -100 adjusted to 0 leaves Ready to Assign alone" do
    line = account("Line of credit", "lineOfCredit", -100_000)
    inflow line, 100_000
    assert_rta 1_000_000
  end

  test "an inflow that brings the card exactly to zero adds nothing" do
    inflow @card, 100_000
    assert_rta 1_000_000
  end

  # [inferred] month_rollover/preview/positive_card_balance.json
  test "only the part that takes the card past zero is added" do
    inflow @card, 150_000
    assert_rta 1_050_000
  end

  test "a card already above zero counts an inflow in full" do
    card = account("Prepaid card", "creditCard", 20_000)
    assert_rta 1_020_000
    inflow card, 30_000
    assert_rta 1_050_000
  end

  test "a positive opening balance on a new card counts in full" do
    account("Fresh card", "creditCard", 75_000)
    assert_rta 1_075_000
  end

  # #458 [engineering]: a marked negative opening adds debt only to the
  # extent the card is below zero. The part that consumes positive card cash
  # reduces the plan only in the opening month. The YNAB sequence was not captured.
  {
    "some positive cash" => [ 160_000, 130_000 ],
    "all positive cash" => [ 30_000, 0 ],
    "all positive cash and then new debt" => [ 20_000, 0 ],
    "no positive cash" => [ 0, 0 ]
  }.each do |name, (earlier, remaining)|
    test "a negative opening consumes #{name} without changing public income" do
      card = travel_to(Time.zone.local(2026, 11, 5, 12)) { account("Backdated opening", "creditCard", -30_000) }
      opening = card.transactions.not_deleted.find_by!(opening_balance: true)
      assert_nil opening.category_id
      inflow card, earlier, date: Date.new(2026, 10, 15) if earlier.positive?
      assert_equal earlier, rta(Date.new(2026, 10, 1))
      assert_equal remaining, rta(NOV)
      assert_equal earlier - 30_000, card.reload.balance
      assert_money card, [ 1_000_000 + remaining, 0, 0 ]
      assert_equal 0, MonthSerializer.new(@plan.reload, NOV).as_json[:income]
      parts = MonthSerializer::Computation.new(@plan.reload, NOV).parts(NOV)
      assert_equal 0, parts[:inflows]
      assert_equal remaining - earlier, parts[:opening_balance_cash]
      assert_equal remaining, parts[:leftover] + parts[:inflows] + parts[:debt_inflow] + parts[:opening_balance_cash] - parts[:cash_overspending] - parts[:assigned]
      assert_equal remaining, parts[:total]
    end
  end

  test "deleting or undoing the deletion of an older categorized cash refund recalculates the opening correction" do
    card = travel_to(Time.zone.local(2026, 11, 5, 12)) { account("Refund before opening", "creditCard", -30_000) }
    refund = write card, 160_000, @groceries, date: Date.new(2026, 10, 15)
    assert_money card, [ 970_000, 160_000, 0 ]

    sign_in_as(@user)
    delete users_budget_account_transaction_path(@plan.public_id, card.public_id, refund.public_id), headers: { "X-Turbo-Request-Id" => "delete-refund" }
    assert_response :redirect
    assert_money card, [ 1_000_000, 0, 0 ]
    post users_budget_undo_path(@plan.public_id), headers: { "X-Turbo-Request-Id" => "undo-refund" }
    assert_equal "Undid deleting the transaction.", flash[:undo_status]
    assert_money card, [ 970_000, 160_000, 0 ]
  end

  test "an inflow on the opening date is still walked after the opening" do
    card = travel_to(Time.zone.local(2026, 11, 5, 12)) { account("Same-day opening", "creditCard", -30_000) }
    inflow card, 160_000, date: Date.new(2026, 11, 5)
    assert_equal 130_000, rta(NOV)
    assert_money card, [ 1_130_000, 0, 0 ]
  end

  # [inferred] The formula applies to outflows in the category too.
  test "a negative row counts only for the part that takes the balance down from above zero" do
    inflow @card, -40_000
    assert_rta 1_000_000
    inflow @card, 200_000
    assert_rta 1_060_000
    inflow @card, -90_000
    assert_rta 1_000_000
  end

  test "a purchase dated earlier and added later recalculates the inflow" do
    inflow @card, 150_000
    assert_rta 1_050_000
    write @card, -30_000, @groceries, date: Date.new(2026, 12, 10)
    assert_rta 1_020_000
  end

  test "each card is measured against its own balance" do
    other = account("Second card", "creditCard", -40_000)
    inflow @card, 120_000
    inflow other, 70_000
    assert_rta 1_050_000
  end

  test "split lines carry the balance from line to line" do
    split @card, [ [ 60_000, @inflow ], [ 30_000, @groceries ], [ 50_000, @inflow ] ]
    assert_rta 1_040_000
  end

  test "editing the row through the v1 API recalculates it" do
    row = inflow @card, 150_000
    assert_rta 1_050_000
    put "/v1/plans/#{@plan.public_id}/transactions/#{row.public_id}", headers: api_headers, as: :json,
      params: { transaction: { amount: 180_000 } }
    assert_response :success
    assert_rta 1_080_000
    put "/v1/plans/#{@plan.public_id}/transactions/#{row.public_id}", headers: api_headers, as: :json,
      params: { transaction: { category_id: @groceries.public_id } }
    assert_response :success
    assert_equal 1_000_000, rta(DEC)
  end

  test "deleting the row and undoing the delete recalculate it" do
    row = inflow @card, 150_000
    sign_in_as(@user)
    post bulk_users_budget_account_transactions_path(@plan.public_id, @card.public_id), params: { operation: "delete", transaction_ids: [ row.public_id ] }
    assert row.reload.deleted
    assert_rta 1_000_000
    post users_budget_undo_path(@plan.public_id), headers: { "X-Turbo-Request-Id" => "t1" }
    assert_not row.reload.deleted
    assert_rta 1_050_000
  end

  test "the same rows on a cash account count in full" do
    cash = account("Overdrawn", "checking", 0)
    inflow cash, -100_000
    assert_rta 900_000
    inflow cash, 150_000
    assert_rta 1_050_000
  end

  test "months before the row are untouched and months after keep the counted amount" do
    inflow @card, 150_000
    assert_equal [ 0, 1_050_000, 1_050_000 ], [ rta(NOV), rta(DEC), rta(JAN) ]
    travel_to Time.zone.local(2027, 1, 5, 12)
    inflow @card, 25_000
    assert_equal [ 0, 1_050_000, 1_075_000 ], [ rta(NOV), rta(DEC), rta(JAN) ]
  end

  test "another plan's card has no effect" do
    other = PlanLifecycle.create_plan(@user, name: "Other plan")
    other_card = Account.open!(budget: other, attributes: { "name" => "Other card", "type" => "creditCard", "balance" => -500_000 })
    writer = TransactionWriter.new(other)
    writer.persist_new!(writer.build("account_id" => other_card.public_id, "date" => "2026-12-15", "amount" => 100_000, "cleared" => "cleared",
      "category_id" => other.categories.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME).public_id))
    assert_rta 1_000_000
    assert_equal 0, MonthSerializer.new(other.reload, DEC).as_json[:to_be_budgeted]
  end

  # The spec defines income as the total categorized to Ready to Assign.
  test "income and the internal category's activity stay the full amount" do
    inflow @card, 150_000
    get "/v1/plans/#{@plan.public_id}/months/2026-12-01", headers: api_headers
    month = response.parsed_body.dig("data", "month")
    assert_equal 1_050_000, month["to_be_budgeted"]
    assert_equal 1_150_000, month["income"]
    internal = month["categories"].find { |category| category["id"] == @inflow.public_id }
    assert_equal 1_150_000, internal["activity"]
  end

  test "a row created through the v1 API that only pays down debt adds nothing" do
    post "/v1/plans/#{@plan.public_id}/transactions", headers: api_headers, as: :json,
      params: { transaction: { account_id: @card.public_id, date: "2026-12-15", amount: 100_000, category_id: @inflow.public_id } }
    assert_response :created
    assert_rta 1_000_000
  end

  # A split line is divided like a row of its own, from the balance the line
  # before it left: the part below zero is debt and moves to or from the
  # payment category, the part above zero is cash [engineering]. Each case:
  # opening card balance, lines, then Ready to Assign, the category's
  # available and the payment category's available, after 100 is assigned to
  # the category. No fixture records these [unverified].
  {
    "purchase then Ready to Assign line, card at 0" => [ 0, [ [ -50_000, :groceries ], [ 50_000, :inflow ] ], [ 900_000, 50_000, 50_000 ] ],
    "purchase then smaller Ready to Assign line, card at 0" => [ 0, [ [ -60_000, :groceries ], [ 20_000, :inflow ] ], [ 900_000, 40_000, 60_000 ] ],
    "purchase then Ready to Assign line, card at -100" => [ -100_000, [ [ -50_000, :groceries ], [ 150_000, :inflow ] ], [ 900_000, 50_000, 50_000 ] ],
    "purchase and refund in one category, card at 0" => [ 0, [ [ -60_000, :groceries ], [ 20_000, :groceries ] ], [ 900_000, 60_000, 40_000 ] ],
    "Ready to Assign line then purchase, card at 0" => [ 0, [ [ 50_000, :inflow ], [ -50_000, :groceries ] ], [ 950_000, 50_000, 0 ] ],
    "smaller Ready to Assign line then purchase, card at 0" => [ 0, [ [ 20_000, :inflow ], [ -60_000, :groceries ] ], [ 920_000, 40_000, 40_000 ] ],
    "Ready to Assign line then purchase, card at -100" => [ -100_000, [ [ 150_000, :inflow ], [ -50_000, :groceries ] ], [ 950_000, 50_000, 0 ] ],
    "purchase then Ready to Assign line, card above zero" => [ 30_000, [ [ -50_000, :groceries ], [ 20_000, :inflow ] ], [ 930_000, 50_000, 20_000 ] ],
    "purchase then negative Ready to Assign line, card above zero" => [ 100_000, [ [ -50_000, :groceries ], [ -60_000, :inflow ] ], [ 950_000, 50_000, 0 ] ],
    "negative Ready to Assign line then purchase, card above zero" => [ 100_000, [ [ -60_000, :inflow ], [ -50_000, :groceries ] ], [ 940_000, 50_000, 10_000 ] ],
    # #433 [inferred]
    "refund then purchase in one category, card at 0" => [ 0, [ [ 20_000, :groceries ], [ -60_000, :groceries ] ], [ 900_000, 60_000, 40_000 ] ],
    "refund past zero, card at -100" => [ -100_000, [ [ 150_000, :groceries ] ], [ 900_000, 250_000, -100_000 ] ],
    "refund on a card above zero" => [ 30_000, [ [ 20_000, :groceries ] ], [ 930_000, 120_000, 0 ] ],
    "refund on a card that stays in debt" => [ -100_000, [ [ 20_000, :groceries ] ], [ 900_000, 120_000, -20_000 ] ]
  }.each do |name, (opening, lines, expected)|
    %i[split rows].each do |shape|
      test "#{name}, as #{shape}: nothing is lost" do
        card = funded_card(opening)
        resolved = lines.map { |amount, key| [ amount, key == :inflow ? @inflow : @groceries ] }
        if shape == :split
          split card, resolved
        else
          # On successive dates: same-date rows are walked outflows first (#440).
          resolved.each_with_index { |(amount, category), index| write card, amount, category, date: Date.new(2026, 12, 10 + index) }
        end
        assert_money card, expected
      end
    end
  end

  # [inferred] #433: the refund is in the month after the purchase, and only
  # the 60 that pays off the debt leaves the payment category.
  test "a refund in the next month counts only its debt part" do
    card = funded_card(0)
    write card, -60_000, @groceries
    assert_money card, [ 900_000, 40_000, 60_000 ]
    travel_to Time.zone.local(2027, 1, 5, 12)
    write card, 100_000, @groceries
    month = MonthSerializer.detail_as_json(@plan.reload, JAN)
    available = month[:categories].index_by { |category| category[:id] }
    payment = @plan.categories.find_by!(payment_account_id: card.id)
    assert_equal [ 900_000, 140_000, 0 ], [ month[:to_be_budgeted], available.dig(@groceries.public_id, :balance), available.dig(payment.public_id, :balance) ]
  end

  # [inferred] Each line is measured against its own card's balance.
  test "a refund on a card at zero takes nothing from another card in debt" do
    card = funded_card(0)
    write card, 20_000, @groceries
    write @card, -60_000, @groceries
    month = MonthSerializer.detail_as_json(@plan.reload, DEC)
    available = month[:categories].index_by { |category| category[:id] }
    payments = [ card, @card ].map { |a| available.dig(@plan.categories.find_by!(payment_account_id: a.id).public_id, :balance) }
    assert_equal [ 900_000, 60_000, 0, 60_000 ], [ month[:to_be_budgeted], available.dig(@groceries.public_id, :balance), *payments ]
  end

  # [engineering] Splits whose lines have one sign keep their values from
  # before #399.
  {
    "two purchases, card at 0" => [ 0, [ -30_000, -40_000 ], [ 900_000, 30_000, 70_000 ] ],
    "two purchases, card above zero" => [ 50_000, [ -30_000, -40_000 ], [ 950_000, 30_000, 20_000 ] ],
    "two refunds, card at -100" => [ -100_000, [ 20_000, 30_000 ], [ 900_000, 150_000, -50_000 ] ]
  }.each do |name, (opening, amounts, expected)|
    test "one-sign split, #{name}" do
      card = funded_card(opening)
      split card, amounts.map { |amount| [ amount, @groceries ] }
      assert_equal expected, money(card)
    end
  end

  test "the bulk and single category lookups agree on mixed splits" do
    card = funded_card(0)
    other = @group.categories.create!(budget: @plan, name: "Other test")
    split card, [ [ -60_000, @groceries ], [ 20_000, @inflow ], [ -15_000, other ], [ 5_000, @groceries ] ]
    split @card, [ [ -50_000, other ], [ 150_000, @inflow ] ]
    ids = [ @groceries.id, other.id ]
    bulk = CreditCardLedger.new(@plan).category_credit_activity_for_month(ids, DEC)
    ledger = CreditCardLedger.new(@plan)
    assert_equal({ @groceries.id => -55_000, other.id => -65_000 }, bulk)
    assert_equal ids.index_with { |id| ledger.category_credit_activity(id, DEC) }, bulk
  end

  # Since #437 such a row is saved without its category. Rows saved before
  # keep it until they are saved again, and are read by the rule of #430: the
  # transfer counts its own cash part, so the category moves the full amount
  # to or from the payment category [inferred].
  test "an older card payment with the internal category counts once" do
    row = write @card, 150_000, nil, payee: @checking.transfer_payee
    assert_equal @checking.id, row.transfer_account_id
    assert_rta 1_050_000
    categorize_as_before row, @inflow
    assert_rta 1_050_000
  end

  test "an older card payment with an ordinary category creates no money" do
    funded_card(-100_000)
    row = write @card, 150_000, nil, payee: @checking.transfer_payee
    categorize_as_before row, @groceries
    assert_equal [ 850_000, 50_000 ], [ @checking.reload.balance, @card.reload.balance ]
    assert_money @card, [ 950_000, 250_000, -300_000 ]
    assert_equal 900_000, money(@card).sum
  end

  test "an older cash advance with an ordinary category loses no money" do
    card = funded_card(50_000)
    row = write card, -80_000, nil, payee: @checking.transfer_payee
    categorize_as_before row, @groceries
    assert_equal [ 1_080_000, -30_000 ], [ @checking.reload.balance, card.reload.balance ]
    assert_money card, [ 980_000, 20_000, 80_000 ]
  end

  test "[engineering] the plan page's query count does not grow with the number of card rows in Ready to Assign" do
    sign_in_as(@user)
    inflow @card, 1_000
    get users_budget_path(@plan.public_id)
    few = count_queries { get users_budget_path(@plan.public_id) }
    assert_response :success
    12.times { inflow @card, 1_000 }
    get users_budget_path(@plan.public_id)
    many = count_queries { get users_budget_path(@plan.public_id) }
    assert_response :success
    assert_equal few, many
  end

  private
    # A category as a row saved before #437 has it, with its month activity.
    def categorize_as_before(row, category)
      TransactionWriter.new(@plan).effects!(row, -1)
      row.update_columns(category_id: category.id)
      TransactionWriter.new(@plan).effects!(Transaction.find(row.id), +1)
    end

    def account(name, type, balance)
      Account.open!(budget: @plan, attributes: { "name" => name, "type" => type, "balance" => balance })
    end

    def inflow(account, amount, date: Date.current)
      write account, amount, @inflow, date: date
    end

    def write(account, amount, category, date: Date.current, payee: nil)
      writer = TransactionWriter.new(@plan)
      writer.persist_new!(writer.build({ "account_id" => account.public_id, "date" => date.iso8601, "amount" => amount,
        "category_id" => category&.public_id, "payee_id" => payee&.public_id, "cleared" => "cleared" }.compact))
    end

    def funded_card(opening)
      card = opening == -100_000 ? @card : travel_to(Time.zone.local(2026, 11, 30, 12)) { account("Split card", "creditCard", opening) }
      @groceries.month_categories.find_or_initialize_by(month: DEC).update!(budgeted: 100_000)
      card
    end

    def money(card)
      month = MonthSerializer.detail_as_json(@plan.reload, DEC)
      available = month[:categories].index_by { |category| category[:id] }
      payment = @plan.categories.find_by!(payment_account_id: card.id)
      [ month[:to_be_budgeted], available.dig(@groceries.public_id, :balance), available.dig(payment.public_id, :balance) ]
    end

    # Ready to Assign plus every available equals cash plus the cards'
    # balances above zero. A balance below zero is debt, held against the
    # payment category and not subtracted from the plan.
    def assert_money(card, expected)
      values = money(card)
      assert_equal expected, values
      accounts = @plan.accounts.not_deleted.to_a
      cash = accounts.reject(&:credit?).sum(&:balance)
      cards = accounts.select(&:credit?).sum { |a| [ a.balance, 0 ].max }
      assert_equal cash + cards, values.sum, "money was lost or created"
    end

    def split(account, lines)
      writer = TransactionWriter.new(@plan)
      writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601, "amount" => lines.sum(&:first), "cleared" => "cleared",
        "subtransactions" => lines.map { |amount, category| { "amount" => amount, "category_id" => category.public_id } }))
    end

    def rta(month)
      MonthSerializer.new(@plan.reload, month).as_json[:to_be_budgeted]
    end

    def assert_rta(milliunits)
      assert_equal milliunits, rta(DEC)
    end

    def api_headers
      @api_headers ||= { "Authorization" => "Bearer #{@user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!}" }
    end

    def count_queries
      count = 0
      counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
      count
    end
end
