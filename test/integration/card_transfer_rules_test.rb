require "test_helper"

# Transfers that touch a credit card: between two cards (#435), and between a
# card and a cash account when a category is sent with them (#437). Every case
# ends with the same question: Ready to Assign plus all categories plus the
# payment categories equals cash plus card balances above zero. Synthetic
# data; no committed fixture records these transfers [unverified].
module CardTransferRules
  extend ActiveSupport::Concern

  NOV = Date.new(2026, 11, 1)
  DEC = Date.new(2026, 12, 1)
  JAN = Date.new(2027, 1, 1)

  included do
    setup do
      travel_to Time.zone.local(2026, 12, 15, 12)
      @user = User.create!(email_address: "card-transfers@example.com", password: "password123")
      @plan = PlanLifecycle.create_plan(@user, name: "Card transfers")
      group = @plan.category_groups.create!(name: "Transfer test")
      @groceries = group.categories.create!(budget: @plan, name: "Groceries test")
      @checking = open_account "Checking", "checking", 1_000_000
      @history = UndoHistory.new(user: @user, budget: @plan, session_key: "s1", token: "tok")
    end
  end

  private
    def open_account(name, type, balance)
      travel_to(Time.zone.local(2026, 10, 31, 12)) { Account.open!(budget: @plan, attributes: { "name" => name, "type" => type, "balance" => balance }) }
    end

    def assign(amount)
      @groceries.month_categories.find_or_initialize_by(month: DEC).update!(budgeted: amount)
    end

    def writer
      TransactionWriter.new(@plan, history: @history)
    end

    def transfer(from, to, amount, date: Date.current, **extra)
      Transaction.transaction do
        writer.persist_new!(writer.build({ "account_id" => from.reload.public_id, "date" => date.iso8601, "amount" => amount,
          "payee_id" => to.transfer_payee.public_id, "cleared" => "cleared" }.merge(extra.stringify_keys)))
      end
    end

    def month_detail(month = DEC)
      MonthSerializer.detail_as_json(@plan.reload, month)
    end

    def rta(month = DEC)
      MonthSerializer.new(@plan.reload, month).as_json[:to_be_budgeted]
    end

    def available(category, month = DEC)
      CategorySerializer.as_json(Category.find(category.id), month: month)[:balance]
    end

    def payment(card, month = DEC)
      available(Category.find_by!(payment_account_id: card.id), month)
    end

    # Ready to Assign plus every category's available, payment categories included.
    def plan_total
      detail = month_detail
      internal = @plan.categories.where(internal: true).pluck(:public_id)
      detail[:to_be_budgeted] + detail[:categories].reject { |category| internal.include?(category[:id]) }.sum { |category| category[:balance] }
    end

    def money_that_exists
      @plan.accounts.not_deleted.to_a.sum { |account| account.credit? ? [ account.balance, 0 ].max : account.balance }
    end

    def assert_money_kept(message = nil)
      assert_equal money_that_exists, plan_total, message
    end
end

# #435. Which of Ready to Assign and the receiving card's payment category
# changes is [inferred]: it is what a cash advance and a payment from checking
# do with the same money.
class CardToCardTransferTest < ActiveSupport::TestCase
  include CardTransferRules

  OPENINGS = [ -100_000, 0, 100_000 ].freeze
  # Short of zero, exactly to it and past it, for a card 100 away from zero.
  AMOUNTS = [ 60_000, 100_000, 160_000 ].freeze

  def self.cash_part(before, amount)
    [ before + amount, 0 ].max - [ before, 0 ].max
  end

  OPENINGS.product(OPENINGS).each do |sending, receiving|
    test "from a card at #{sending / 1000} to a card at #{receiving / 1000}, entered from either side" do
      from = open_account "From", "creditCard", sending
      to = open_account "To", "creditCard", receiving
      assert_money_kept "before any transfer"
      start = [ rta, payment(from), payment(to) ]
      AMOUNTS.product([ false, true ]).each do |amount, from_receiver|
        ActiveRecord::Base.transaction(requires_new: true) do
          from_receiver ? transfer(to, from, amount) : transfer(from, to, -amount)
          cash = self.class.cash_part(sending, -amount) + self.class.cash_part(receiving, amount)
          expected = [ start[0] + [ cash, 0 ].max, start[1], start[2] + [ cash, 0 ].min ]
          label = "#{amount / 1000}#{', entered on the receiving card' if from_receiver}"
          assert_equal expected, [ rta, payment(from), payment(to) ], label
          assert_money_kept label
          raise ActiveRecord::Rollback
        end
      end
    end

    # Only the total is compared: the two steps spread it differently between
    # Ready to Assign and the payment category.
    test "the total from a card at #{sending / 1000} to a card at #{receiving / 1000} is that of two steps through checking" do
      from = open_account "From", "creditCard", sending
      to = open_account "To", "creditCard", receiving
      AMOUNTS.each do |amount|
        totals = [ -> { transfer(from, to, -amount) }, -> { transfer(from, @checking, -amount); transfer(@checking, to, -amount) } ].map do |movement|
          total = nil
          ActiveRecord::Base.transaction(requires_new: true) do
            movement.call
            total = plan_total
            raise ActiveRecord::Rollback
          end
          total
        end
        assert_equal totals.last, totals.first, "moving #{amount / 1000}"
      end
    end
  end

  test "the case of the issue: 50 from a card at +50 to a card at -100" do
    visa = open_account "Visa", "creditCard", 50_000
    mastercard = open_account "Mastercard", "creditCard", -100_000
    before = rta
    transfer visa, mastercard, -50_000
    assert_equal [ before, 0, -50_000 ], [ rta, payment(visa), payment(mastercard) ]
    assert_money_kept
  end

  test "cash used and cash created by one pair net out" do
    from = open_account "From", "creditCard", 30_000
    to = open_account "To", "creditCard", -10_000
    before = rta
    transfer from, to, -50_000
    assert_equal [ before + 10_000, 0 ], [ rta, payment(to) ]
    assert_money_kept
  end

  [ %w[lineOfCredit creditCard], %w[creditCard lineOfCredit], %w[lineOfCredit lineOfCredit] ].each do |sending, receiving|
    test "from a #{sending} to a #{receiving}, each pair counts once" do
      from = open_account "From", sending, 50_000
      to = open_account "To", receiving, -100_000
      transfer from, to, -50_000
      assert_equal(-50_000, payment(to))
      assert_money_kept

      from = open_account "Owing", sending, -100_000
      to = open_account "Empty", receiving, 0
      before = rta
      transfer from, to, -70_000
      assert_equal before + 70_000, rta
      assert_money_kept
    end
  end

  test "a pair counts in its own month, against the balances of that month" do
    visa = open_account "Visa", "creditCard", 50_000
    mastercard = open_account "Mastercard", "creditCard", -100_000
    transfer visa, mastercard, -50_000, date: Date.new(2026, 11, 20)
    ledger = CreditCardLedger.new(@plan)
    assert_equal({ mastercard.id => 50_000 }, ledger.card_transfer_payments(NOV))
    assert_empty ledger.card_transfer_payments(DEC)
    assert_equal(-50_000, payment(mastercard, NOV))

    owing = open_account "Owing", "creditCard", -100_000
    empty = open_account "Empty", "creditCard", 0
    before = [ rta(NOV), rta(DEC) ]
    transfer owing, empty, -70_000
    assert_equal [ before[0], before[1] + 70_000 ], [ rta(NOV), rta(DEC) ]
  end

  test "an edit, a delete, Undo and Redo recount the pair" do
    visa = open_account "Visa", "creditCard", 50_000
    mastercard = open_account "Mastercard", "creditCard", -100_000
    row = transfer visa, mastercard, -50_000
    assert_equal(-50_000, payment(mastercard))

    Transaction.transaction { writer.update!(row.reload, { "amount" => -20_000 }, rebuild_subs: false) }
    assert_equal(-20_000, payment(mastercard))
    assert_money_kept
    @history.undo!
    assert_equal(-50_000, payment(mastercard))
    @history.redo!
    assert_equal(-20_000, payment(mastercard))

    Transaction.transaction { writer.destroy!(row.reload) }
    assert_equal 0, payment(mastercard)
    assert_money_kept
    @history.undo!
    assert_equal(-20_000, payment(mastercard))
    assert_money_kept
    @history.redo!
    assert_equal 0, payment(mastercard)
    assert_money_kept
  end

  # Rows saved before #437 can have a category. Its line already counts its
  # own cash part, so the pair counts only the other side's.
  test "an older pair with a category on the side that uses cash is not counted twice" do
    assign 100_000
    visa = open_account "Visa", "creditCard", 50_000
    mastercard = open_account "Mastercard", "creditCard", -100_000
    row = transfer visa, mastercard, -50_000
    TransactionWriter.new(@plan).effects!(row, -1)
    row.update_columns(category_id: @groceries.id)
    TransactionWriter.new(@plan).effects!(Transaction.find(row.id), +1)
    assert_equal [ 50_000, 0 ], [ available(@groceries), payment(mastercard) ]
    assert_money_kept
  end
end

# #437. A transfer between two on-budget accounts has no category, whichever
# path saves it. The amounts are the issue's: 1,000 in checking, a card at
# -100 and a payment of 150, so 900 exists.
class CategorylessCardTransferTest < ActionDispatch::IntegrationTest
  include CardTransferRules

  setup do
    assign 100_000
  end

  # name => [ opening card balance, amount on the checking side ]
  MOVES = { "payment" => [ -100_000, -150_000 ], "advance" => [ 50_000, 80_000 ] }.freeze
  # Ready to Assign, Groceries, the payment category.
  EXPECTED = { "payment" => [ 950_000, 100_000, -150_000 ], "advance" => [ 980_000, 100_000, 0 ] }.freeze

  MOVES.each do |move, (opening, amount)|
    %w[checking card].each do |side|
      %w[plain split].each do |shape|
        # #457 [reference] v1 refuses a split on a transfer between two
        # on-budget accounts, so the split shape is a 400 here; the stored-row
        # cases further down write such rows through the writer.
        if shape == "split"
          test "v1 create: a #{move} entered on the #{side} side as a split row is refused and nothing is written" do
            body = transfer_body(move, side, shape)
            before = money_that_exists
            post transactions_path, headers: api_headers, as: :json, params: { transaction: body }
            assert_response :bad_request
            assert_equal TransactionWriter::SPLIT_ON_BUDGET_TRANSFER, response.parsed_body.dig("error", "detail")
            assert_equal 0, @plan.transactions.not_deleted.where(amount: body[:amount]).count
            assert_equal before, money_that_exists
          end

          test "v1 bulk create: a #{move} entered on the #{side} side as a split row is refused and nothing is written" do
            body = transfer_body(move, side, shape)
            post transactions_path, headers: api_headers, as: :json, params: { transactions: [ body ] }
            assert_response :bad_request
            assert_equal 0, @plan.transactions.not_deleted.where(amount: body[:amount]).count
          end
        else
          test "v1 create: a #{move} entered on the #{side} side as a #{shape} row keeps no category" do
            body = transfer_body(move, side, shape)
            post transactions_path, headers: api_headers, as: :json, params: { transaction: body }
            assert_response :created
            assert_nil response.parsed_body.dig("data", "transaction", "category_id")
            assert_moved move
          end

          test "v1 bulk create: a #{move} entered on the #{side} side as a #{shape} row keeps no category" do
            body = transfer_body(move, side, shape)
            post transactions_path, headers: api_headers, as: :json, params: { transactions: [ body ] }
            assert_response :created
            assert_moved move
          end
        end
      end

      test "v1 update: a category sent for a #{move} on the #{side} side is ignored" do
        card = card_for(move)
        row = transfer(*ends(side, card), side == "checking" ? amount : -amount)
        put "#{transactions_path}/#{row.public_id}", headers: api_headers, as: :json,
          params: { transaction: { category_id: @groceries.public_id } }
        assert_response :success
        assert_nil response.parsed_body.dig("data", "transaction", "category_id")
        assert_moved move
      end

      test "v1 bulk update: a category sent for a #{move} on the #{side} side is ignored" do
        card = card_for(move)
        row = transfer(*ends(side, card), side == "checking" ? amount : -amount)
        patch transactions_path, headers: api_headers, as: :json,
          params: { transactions: [ { id: row.public_id, category_id: @groceries.public_id } ] }
        assert_response :success
        assert_nil row.reload.category_id
        assert_moved move
      end

      test "an ordinary row changed into a #{move} on the #{side} side loses its category" do
        card = card_for(move)
        account, other = ends(side, card)
        signed = side == "checking" ? amount : -amount
        row = Transaction.transaction do
          writer.persist_new!(writer.build("account_id" => account.reload.public_id, "date" => Date.current.iso8601, "amount" => signed,
            "payee_name" => "Test store", "category_id" => @groceries.public_id, "cleared" => "cleared"))
        end
        assert_equal @groceries.id, row.category_id
        put "#{transactions_path}/#{row.public_id}", headers: api_headers, as: :json,
          params: { transaction: { payee_id: other.transfer_payee.public_id, category_id: @groceries.public_id } }
        assert_response :success
        assert_nil row.reload.category_id
        assert_moved move
      end

      test "an older #{move} with a category on the #{side} side keeps it until it is saved, then returns its activity" do
        card = card_for(move)
        row = transfer(*ends(side, card), side == "checking" ? amount : -amount)
        categorize_as_before row
        assert_not_equal 0, activity
        Transaction.transaction { writer.update!(row.reload, { "memo" => "seen", "category_id" => @groceries.public_id }, rebuild_subs: false) }
        assert_nil row.reload.category_id
        assert_equal 0, activity
        assert_moved move

        @history.undo!
        assert_equal @groceries.id, row.reload.category_id
        @history.redo!
        assert_nil row.reload.category_id
        assert_moved move
      end

      test "an older #{move} with a category on the #{side} side is cleared by a save of the other side" do
        card = card_for(move)
        row = transfer(*ends(side, card), side == "checking" ? amount : -amount)
        categorize_as_before row
        Transaction.transaction { writer.update!(row.reload.transfer_transaction, { "memo" => "seen" }, rebuild_subs: false) }
        assert_nil row.reload.category_id
        assert_equal 0, activity
        assert_moved move
      end

      test "an older split #{move} with categories on its lines on the #{side} side is cleared by a save of either side" do
        %i[same other].each do |saved|
          ActiveRecord::Base.transaction(requires_new: true) do
            card = card_for(move)
            signed = side == "checking" ? amount : -amount
            row = transfer(*ends(side, card), signed, subtransactions: lines(signed))
            row.sub_transactions.each do |sub|
              sub.update!(category: @groceries)
              writer.send(:apply_sub_amounts, sub, +1)
            end
            assert_equal signed, activity
            target = saved == :same ? row.reload : row.reload.transfer_transaction
            Transaction.transaction { writer.update!(target, { "memo" => "seen" }, rebuild_subs: false) }
            assert_equal [ nil, nil ], row.reload.sub_transactions.not_deleted.map(&:category_id)
            assert_equal 0, activity, "saved on the #{saved} side"
            assert_moved move
            raise ActiveRecord::Rollback
          end
        end
      end

      test "editing, deleting, Undo and Redo of a #{move} entered on the #{side} side keep the plan's money" do
        card = card_for(move)
        signed = side == "checking" ? amount : -amount
        row = transfer(*ends(side, card), signed, category_id: @groceries.public_id)
        assert_nil row.category_id
        assert_moved move
        Transaction.transaction { writer.update!(row.reload, { "amount" => signed / 2, "category_id" => @groceries.public_id }, rebuild_subs: false) }
        assert_money_kept "after the edit"
        @history.undo!
        assert_moved move
        @history.redo!
        assert_money_kept "after redoing the edit"
        Transaction.transaction { writer.destroy!(row.reload) }
        assert_money_kept "after the delete"
        @history.undo!
        assert_money_kept "after undoing the delete"
        @history.redo!
        assert_money_kept "after redoing the delete"
        assert_equal 0, activity
      end
    end

    # The lines of a split that is itself a transfer have no category and are
    # still not uncategorized spending: next month is that of the plain row.
    test "a split #{move} on the checking side leaves next month's Ready to Assign as the plain row does" do
      # Before the rolled-back blocks, which would take the card and the session with them.
      card_for(move)
      api_headers
      months = %w[plain split].map do |shape|
        value = nil
        ActiveRecord::Base.transaction(requires_new: true) do
          if shape == "split"
            # Written through the writer: v1 no longer accepts this split (#457).
            writer = TransactionWriter.new(@plan)
            body = transfer_body(move, "checking", shape).deep_stringify_keys
            Transaction.transaction { writer.persist_new!(writer.build(body)) }
          else
            post transactions_path, headers: api_headers, as: :json, params: { transaction: transfer_body(move, "checking", shape) }
            assert_response :created
          end
          value = rta(JAN)
          raise ActiveRecord::Rollback
        end
        value
      end
      assert_equal months.first, months.last
    end
  end

  test "the register form keeps no category on a transfer, when adding and when editing" do
    card = card_for("payment")
    sign_in_as(@user)
    form = { date: Date.current.iso8601, payee: "To/From #{card.name}", category_id: @groceries.public_id, memo: "", outflow: "150.00", inflow: "" }
    post users_budget_account_transactions_path(@plan.public_id, @checking.public_id), params: { transaction: form }
    row = @checking.transactions.not_deleted.find_by!(transfer_account_id: card.id)
    assert_nil row.category_id
    assert_moved "payment"

    categorize_as_before row
    patch users_budget_account_transaction_path(@plan.public_id, @checking.public_id, row.public_id), params: { transaction: form.merge(memo: "seen") }
    assert_equal "seen", row.reload.memo
    assert_nil row.category_id
    assert_equal 0, activity
    assert_moved "payment"
  end

  # The register's bulk actions don't categorize, and they refuse transfers.
  test "the register's bulk actions leave a transfer alone" do
    card = card_for("payment")
    row = transfer @checking, card, -150_000
    sign_in_as(@user)
    post bulk_users_budget_account_transactions_path(@plan.public_id, @checking.public_id), params: { operation: "duplicate", transaction_ids: [ row.public_id ] }
    assert_match(/transfer, payment or loan row/, flash[:alert])
    assert_moved "payment"
  end

  test "an imported row keeps no category when it is a transfer, or becomes one" do
    card = card_for("payment")
    row = transfer @checking, card, -150_000, category_id: @groceries.public_id, import_id: "synthetic:1"
    assert_nil row.category_id
    Transaction.transaction { writer.destroy!(row) }

    imported = Transaction.transaction do
      writer.persist_new!(writer.build("account_id" => @checking.reload.public_id, "date" => Date.current.iso8601, "amount" => -150_000,
        "payee_name" => "Bank text", "import_payee_name" => "Bank text", "import_id" => "synthetic:2", "category_id" => @groceries.public_id, "cleared" => "cleared"))
    end
    Transaction.transaction { writer.update!(imported, { "payee_id" => card.transfer_payee.public_id }, rebuild_subs: false) }
    assert_nil imported.reload.category_id
    assert_moved "payment"
  end

  test "a transfer schedule with a category posts without it" do
    card = card_for("payment")
    scheduled = @plan.scheduled_transactions.create!(account: @checking, transfer_account: card, payee: card.transfer_payee, category: @groceries,
      amount: -150_000, frequency: "monthly", date_first: Date.current + 3, date_next: Date.current + 3)
    row = ScheduledEntry.new(@plan).enter_now!(scheduled)
    assert_nil row.category_id
    assert_nil row.transfer_transaction.category_id
    assert_moved "payment"
  end

  test "a due transfer schedule with a category is posted by the job without it" do
    card = card_for("payment")
    @plan.scheduled_transactions.create!(account: @checking, transfer_account: card, payee: card.transfer_payee, category: @groceries,
      amount: -150_000, frequency: "monthly", date_first: Date.current, date_next: Date.current)
    ScheduledPosting.run!
    assert_nil @checking.transactions.not_deleted.find_by!(transfer_account_id: card.id).category_id
    assert_moved "payment"
  end

  test "a transfer between two cards keeps no category" do
    from = open_account "From", "creditCard", -100_000
    to = open_account "To", "creditCard", -300_000
    row = transfer from, to, -150_000, category_id: @groceries.public_id
    assert_equal [ nil, nil ], [ row.category_id, row.transfer_transaction.category_id ]
    assert_money_kept
  end

  test "a transfer to a tracking account keeps its category" do
    asset = open_account "Asset", "otherAsset", 0
    row = transfer @checking, asset, -40_000, category_id: @groceries.public_id
    assert_equal @groceries.id, row.category_id
    assert_equal(-40_000, activity)
  end

  private
    def transactions_path = "/v1/plans/#{@plan.public_id}/transactions"

    def card_for(move)
      @plan.accounts.not_deleted.find_by(name: "Visa") || open_account("Visa", "creditCard", MOVES.fetch(move).first)
    end

    # The account the row is entered in, then the one it transfers to.
    def ends(side, card)
      side == "checking" ? [ @checking, card ] : [ card, @checking ]
    end

    def lines(amount)
      first = amount / 3
      [ { "amount" => first, "category_id" => @groceries.public_id }, { "amount" => amount - first, "category_id" => @groceries.public_id } ]
    end

    def transfer_body(move, side, shape)
      account, other = ends(side, card_for(move))
      amount = MOVES.fetch(move).last * (side == "checking" ? 1 : -1)
      body = { account_id: account.public_id, date: Date.current.iso8601, amount: amount, payee_id: other.transfer_payee.public_id, cleared: "cleared" }
      shape == "split" ? body.merge(subtransactions: lines(amount)) : body.merge(category_id: @groceries.public_id)
    end

    def categorize_as_before(row)
      TransactionWriter.new(@plan).effects!(row, -1)
      row.update_columns(category_id: @groceries.id)
      TransactionWriter.new(@plan).effects!(Transaction.find(row.id), +1)
    end

    def activity
      @groceries.month_categories.find_by(month: DEC)&.activity.to_i
    end

    def assert_moved(move)
      card = card_for(move)
      assert_equal EXPECTED.fetch(move), [ rta, available(@groceries), payment(card) ]
      assert_equal move == "payment" ? 900_000 : 1_080_000, money_that_exists
      assert_money_kept
    end

    def api_headers
      @api_headers ||= { "Authorization" => "Bearer #{@user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!}" }
    end
end
