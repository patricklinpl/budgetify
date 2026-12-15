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

  test "credit-only and mixed overspending use the existing cash-first split without writes" do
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

  test "unclassified rows keep a neutral chip unless another row has real cash overspending" do
    spend @card, @groceries, 25_000
    @dining.month_categories.create!(month: @month, budgeted: -5_000)
    assert_read_only_chip "2", nil, nil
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

  private
    def new_category(name)
      @group.categories.create!(budget: @plan, name: name)
    end

    def open_account(name, type, balance)
      Account.open!(budget: @plan, attributes: { "name" => name, "type" => type, "balance" => balance })
    end

    def spend(account, category, amount)
      writer = TransactionWriter.new(@plan)
      writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601,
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
