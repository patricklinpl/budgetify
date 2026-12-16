require "test_helper"

class OverspentChipKindTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(email_address: "chip-kind@example.com", password: "password123")
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Overspent chip kinds")
    @group = @plan.category_groups.create!(name: "Chip test")
    @groceries = new_category("Groceries test")
    @dining = new_category("Dining test")
    @checking = open_account("Checking", "checking", 100_000)
    @card = open_account("Visa", "creditCard", 0)
    @month = Date.current.beginning_of_month
  end

  test "credit-only and mixed overspending use the credit-first split without writes" do
    spend @card, @groceries, 25_000
    assert_read_only_chip "1", "credit", "Credit overspending only"
    spend @checking, @dining, 5_000
    assert_read_only_chip "2", "cash", "Includes cash overspending"
    # A positive or zero category doesn't enter the count. Covering just the
    # cash row leaves the card short and changes the displayed chip to credit.
    MonthAssignment.set!(budget: @plan, category: @dining, month: @month, amount: 5_000, user: @user)
    assert_read_only_chip "1", "credit", "Credit overspending only"
  end

  test "the positive-balance part of a card purchase counts as cash" do
    positive_card = open_account("Positive Visa", "creditCard", 20_000)
    spend positive_card, @groceries, 30_000
    assert_read_only_chip "1", "cash", "Includes cash overspending"
  end

  # [engineering] Only net card spending can make a shortfall credit, so
  # money moved out of an empty category is cash overspending.
  test "a shortfall with no card spending behind it counts as cash" do
    spend @card, @groceries, 25_000
    assert_read_only_chip "1", "credit", "Credit overspending only"
    @dining.month_categories.create!(month: @month, budgeted: -5_000)
    assert_read_only_chip "2", "cash", "Includes cash overspending"
    spend @checking, new_category("Cash test"), 5_000
    assert_read_only_chip "3", "cash", "Includes cash overspending"
  end

  test "unverified saved views and Show Hidden keep the previous neutral uncounted chip" do
    spend @checking, @groceries, 5_000
    view = @plan.saved_views.create!(name: "Only groceries")
    view.saved_view_categories.create!(category: @groceries)
    [ { view: view.public_id }, { hidden: 1 } ].each do |params|
      get users_budget_path(@plan.public_id, params)
      assert_select "a.shell-chip", text: "Overspent"
      assert_select "#overspent-chip-status", count: 0
      assert_select "[class*='shell-chip--overspent-']", count: 0
    end
  end

  test "bulk classification matches the single category ledger for ordered splits, refunds and month isolation" do
    positive_card = open_account("Positive Visa", "creditCard", 20_000)
    writer = TransactionWriter.new(@plan)
    writer.persist_new!(writer.build("account_id" => positive_card.public_id, "date" => Date.current.iso8601,
      "amount" => -30_000, "payee_name" => "Split store", "cleared" => "uncleared", "subtransactions" => [
        { "amount" => -20_000, "category_id" => @dining.public_id },
        { "amount" => -10_000, "category_id" => @groceries.public_id }
      ]))
    spend positive_card, @groceries, -2_500
    spend positive_card, @groceries, 4_000
    # Same-date outflows are walked in order of public id (#440).
    positive_card.transactions.find_by!(amount: -30_000).update_columns(public_id: "00000000-0000-4000-8000-000000000001")
    positive_card.transactions.find_by!(amount: -4_000).update_columns(public_id: "ffffffff-ffff-4fff-8fff-ffffffffffff")
    spend @card, @groceries, 3_000, date: @month.prev_month

    ledger = CreditCardLedger.new(@plan)
    ids = [ @groceries.id, @dining.id ]
    current = ledger.category_credit_activity_for_month(ids, @month)
    # [engineering] The card is at +20: the split's first line uses exactly
    # that cash, so the second line is the one that borrows, as with two rows.
    assert_equal({ @groceries.id => -11_500, @dining.id => 0 }, current)
    assert_equal ids.index_with { |id| ledger.category_credit_activity(id, @month) }, current
    # [engineering] The earlier, unrequested line still moves the balance.
    assert_equal({ @groceries.id => -11_500 }, ledger.category_credit_activity_for_month([ @groceries.id ], @month))
    assert_equal({ @groceries.id => -3_000 }, ledger.category_credit_activity_for_month(ids, @month.prev_month))
  end

  test "a credit-only grid does not add per-card-transaction or per-category SQL reads" do
    8.times do |i|
      category = new_category("Credit batch #{i + 1}")
      5.times { spend @card, category, 1_000 }
    end
    path = users_budget_path(@plan.public_id)
    original = PlanGrid.method(:overspent_chip)
    PlanGrid.define_singleton_method(:overspent_chip) { |*, **| [ 8, nil ] }
    begin
      without_chip = count_selects { get path }
    ensure
      PlanGrid.define_singleton_method(:overspent_chip, original)
    end
    with_chip = count_selects { get path }
    assert_select "a.shell-chip--overspent-credit", text: "8 Overspent"
    delta = with_chip.keys.to_h { |key| [ key, with_chip.fetch(key) - without_chip.fetch(key) ] }
    assert_operator delta.fetch(:uncached), :<=, 4, delta.inspect
    # The chip's four ledger reads; funding builds a ledger earlier in the
    # request (#435), so all four can come from the query cache.
    assert_operator delta.fetch(:cached), :<=, 4, delta.inspect
    assert_operator delta.fetch(:individual_split_reads), :<=, 0, delta.inspect
  end

  private
    def count_selects
      counts = { uncached: 0, cached: 0, individual_split_reads: 0 }
      counter = ->(*, payload) do
        sql = payload.fetch(:sql)
        next if payload[:name] == "SCHEMA" || !sql.match?(/\ASELECT\b/i)

        counts[payload[:cached] ? :cached : :uncached] += 1
        if sql.match?(/FROM "sub_transactions".*"transaction_id" =/i)
          counts[:individual_split_reads] += 1
        end
      end
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
      counts
    end

    def new_category(name)
      @group.categories.create!(budget: @plan, name: name)
    end

    def open_account(name, type, balance)
      Account.open!(budget: @plan, attributes: { "name" => name, "type" => type, "balance" => balance })
    end

    def spend(account, category, amount, date: Date.current)
      writer = TransactionWriter.new(@plan)
      writer.persist_new!(writer.build("account_id" => account.public_id, "date" => date.iso8601,
        "amount" => -amount, "payee_name" => "Proof store", "category_id" => category.public_id, "cleared" => "uncleared"))
    end

    def assert_read_only_chip(count, kind, description)
      before = [ @plan.reload.knowledge, Transaction.count, MoneyMovement.count, UndoStep.count ]
      get users_budget_path(@plan.public_id, filter: "overspent")
      assert_response :success
      assert_select "a.shell-chip[aria-current=true]", text: "#{count} Overspent"
      if kind
        assert_select "a.shell-chip--overspent-#{kind}[aria-describedby=overspent-chip-status]", text: "#{count} Overspent"
        assert_select "#overspent-chip-status", text: description
      else
        assert_select "[class*='shell-chip--overspent-']", count: 0
        assert_select "#overspent-chip-status", count: 0
      end
      assert_equal before, [ @plan.reload.knowledge, Transaction.count, MoneyMovement.count, UndoStep.count ]
    end
end
