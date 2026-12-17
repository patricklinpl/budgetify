require "test_helper"

# Move money (#408). [reference] = fixtures/undocumented/assignments/move_money/
# {move_between_categories,cancel}.json. [engineering] = our choices.
# Synthetic data.
class MoveMoneyTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(email_address: "move@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Move plan")
    # The new plan has default categories; use two of them.
    @groceries = @budget.categories.find_by!(name: "Groceries")
    @dining = @budget.categories.find_by!(name: "Dining out")
    @month = Date.current.beginning_of_month
    @account = @budget.accounts.create!(name: "Checking", type: "checking", balance: 1_000_000)
    MonthAssignment.set!(budget: @budget, category: @groceries, month: @month, amount: 100_000, user: @user)
  end

  test "[reference] moving 30.00 gives Groceries 70.00, Dining out 30.00, Ready to Assign unchanged, one movement" do
    rta = rta_now
    balance = @account.reload.balance
    movements = @budget.money_movements.count

    get move_users_budget_category_path(@budget.public_id, @groceries.public_id)
    assert_response :success
    assert_select "select[name=destination_id] option:first-child", text: /\AReady to Assign/
    assert_select "option", text: "Dining out, $0.00", count: 1
    assert_select "option", text: /\AGroceries,/, count: 0
    post move_users_budget_category_path(@budget.public_id, @groceries.public_id), params: move_params("30", @dining)
    assert_redirected_to users_budget_path(@budget.public_id)
    follow_redirect!
    assert_select ".flash, [role=status], body", text: /Moved \$30\.00 from Groceries to Dining out/

    assert_equal [ 70_000, 0, 70_000 ], figures(@groceries)
    assert_equal [ 30_000, 0, 30_000 ], figures(@dining)
    assert_equal rta, rta_now
    assert_equal balance, @account.reload.balance
    assert_equal movements + 1, @budget.money_movements.count
    movement = @budget.money_movements.order(:id).last
    assert_equal [ @groceries.id, @dining.id, 30_000 ], [ movement.from_category_id, movement.to_category_id, movement.amount ]

    get moves_users_budget_path(@budget.public_id)
    assert_select "td", text: "Moved: Groceries to Dining out", count: 1
  end

  test "[reference] Cancel changes nothing" do
    before = snapshot
    get move_users_budget_category_path(@budget.public_id, @groceries.public_id)
    assert_select "a", text: "Cancel"
    assert_equal before, snapshot
  end

  test "moving to Ready to Assign lowers Assigned and raises Ready to Assign" do
    rta = rta_now
    post move_users_budget_category_path(@budget.public_id, @groceries.public_id), params: move_params("30", "ready_to_assign")
    assert_redirected_to users_budget_path(@budget.public_id)
    assert_equal [ 70_000, 0, 70_000 ], figures(@groceries)
    assert_equal rta + 30_000, rta_now
    movement = @budget.money_movements.order(:id).last
    assert_equal [ @groceries.id, nil, 30_000 ], [ movement.from_category_id, movement.to_category_id, movement.amount ]
  end

  test "a card's payment category is a destination" do
    card = @budget.accounts.create!(name: "Visa", type: "creditCard", balance: 0)
    payment = @budget.categories.not_deleted.find_by!(payment_account_id: card.id)
    get move_users_budget_category_path(@budget.public_id, @groceries.public_id)
    assert_select "option[value='#{payment.public_id}']"
    post move_users_budget_category_path(@budget.public_id, @groceries.public_id), params: move_params("5", payment)
    assert_redirected_to users_budget_path(@budget.public_id)
    assert_equal 5_000, figures(payment)[0]
  end

  test "[engineering] every refusal changes nothing and keeps the typed amount and destination" do
    hidden = @groceries.category_group.categories.create!(budget: @budget, name: "Old", hidden: true)
    deleted = @groceries.category_group.categories.create!(budget: @budget, name: "Gone", deleted: true)
    internal = @budget.categories.find_by!(internal: true)
    card = @budget.accounts.create!(name: "Visa", type: "creditCard", balance: 0)
    payment = @budget.categories.not_deleted.find_by!(payment_account_id: card.id)
    other_plan = PlanLifecycle.create_plan(@user, name: "Second plan")
    foreign = other_plan.category_groups.create!(name: "G").categories.create!(budget: other_plan, name: "Theirs")
    stranger = User.create!(email_address: "stranger-move@example.com", password: "password123")
    stranger_plan = PlanLifecycle.create_plan(stranger, name: "Stranger plan")
    theirs = stranger_plan.category_groups.create!(name: "G").categories.create!(budget: stranger_plan, name: "Not yours")
    before = snapshot

    [
      [ "150", @dining.public_id, /Groceries has only \$100\.00 available/ ],
      [ "0", @dining.public_id, /greater than zero/ ],
      [ "-5", @dining.public_id, /greater than zero/ ],
      [ "abc", @dining.public_id, /Use numbers/ ],
      [ "", @dining.public_id, /Enter an amount/ ],
      [ "1.005", @dining.public_id, /at most 2 decimal places/ ],
      [ "10", hidden.public_id, /Choose where to move/ ],
      [ "10", deleted.public_id, /Choose where to move/ ],
      [ "10", internal.public_id, /Choose where to move/ ],
      [ "10", foreign.public_id, /Choose where to move/ ],
      [ "10", theirs.public_id, /Choose where to move/ ],
      [ "10", @groceries.public_id, /Choose where to move/ ],
      [ "10", "", /Choose where to move/ ]
    ].each do |amount, destination, message|
      post move_users_budget_category_path(@budget.public_id, @groceries.public_id), params: { month: @month.iso8601, amount: amount, destination_id: destination }
      assert_response :unprocessable_entity, "#{amount} -> #{destination}"
      assert_select "[role=alert]", text: message
      assert_select "[role=alert]", text: /Nothing was changed/
      assert_select "input[name=amount][value=?]", amount
    end
    post move_users_budget_category_path(@budget.public_id, @groceries.public_id), params: { month: @month.iso8601, amount: "150", destination_id: @dining.public_id }
    assert_select "option[selected][value=?]", @dining.public_id

    # a payment category as source, a hidden source, a foreign source
    [ payment, hidden ].each do |source|
      post move_users_budget_category_path(@budget.public_id, source.public_id), params: move_params("1", @dining)
      assert_includes [ 404, 422 ], response.status
    end
    post move_users_budget_category_path(@budget.public_id, theirs.public_id), params: move_params("1", @dining)
    assert_response :not_found
    assert_equal before, snapshot
  end

  test "[engineering] a form opened for another month is refused" do
    before = snapshot
    post move_users_budget_category_path(@budget.public_id, @groceries.public_id), params: move_params("10", @dining).merge(month: (@month - 1.month).iso8601)
    assert_response :unprocessable_entity
    assert_select "[role=alert]", text: /The month changed\. Review and try again\./
    post move_users_budget_category_path(@budget.public_id, @groceries.public_id), params: move_params("10", @dining).merge(month: "junk")
    assert_response :unprocessable_entity
    assert_equal before, snapshot
  end

  test "the grid links a positive Available to the Move money page and keeps Cover for overspent rows" do
    @budget.transactions.create!(account: @account, date: @month, amount: -43_210, category: @dining).apply_amounts!(1)
    get users_budget_path(@budget.public_id)
    # The link's text keeps the state and the amount for screen readers.
    assert_select "a.budget-grid__move[href=?]", move_users_budget_category_path(@budget.public_id, @groceries.public_id) do |links|
      assert_match(/\AMove money from Groceries: .+\$100\.00\z/, links.first.text.squish)
      assert_nil links.first["aria-label"]
    end
    assert_select "a.budget-grid__move[href=?]", move_users_budget_category_path(@budget.public_id, @dining.public_id), count: 0
    assert_select "a[aria-label='Cover overspending for Dining out']"
  end

  test "a category in a hidden group has no link, and its page says it cannot be moved from" do
    @groceries.category_group.update!(hidden: true)
    get users_budget_path(@budget.public_id, hidden: 1)
    assert_select "a.budget-grid__move[href=?]", move_users_budget_category_path(@budget.public_id, @groceries.public_id), count: 0
    get move_users_budget_category_path(@budget.public_id, @groceries.public_id)
    assert_select "form.move-form", count: 0
    assert_select "p", text: "Money cannot be moved from Groceries while it or its group is hidden."
  end

  test "[engineering] a category deleted or hidden after the lookup takes no money and gives none" do
    { @dining => { deleted: true }, @groceries => { hidden: true } }.each do |category, change|
      before = snapshot
      stale_source, stale_destination = Category.find(@groceries.id), Category.find(@dining.id)
      Category.where(id: category.id).update_all(change)
      assert_raises(MoneyMove::Refused) do
        MoneyMove.move!(budget: @budget, source: stale_source, destination: stale_destination, month: @month, amount: 30_000, user: @user)
      end
      assert_equal before, snapshot
      Category.where(id: category.id).update_all(deleted: false, hidden: false)
    end

    overspent = Category.find(@dining.id)
    MonthAssignment.set!(budget: @budget, category: @dining, month: @month, amount: -10_000, user: @user)
    before = snapshot
    [ [ @dining, { deleted: true } ], [ @groceries, { deleted: true } ], [ @groceries, { hidden: true } ] ].each do |category, change|
      Category.where(id: category.id).update_all(change)
      assert_raises(CoverOverspending::Refused) do
        CoverOverspending.cover!(budget: @budget, target: overspent, source: @groceries, month: @month, user: @user, expected_deficit: 10_000)
      end
      assert_equal before, snapshot
      Category.where(id: category.id).update_all(deleted: false, hidden: false)
    end
  end

  test "[engineering] a destination whose Assigned is at the storage limit refuses the move" do
    MonthCategory.find_or_create_by!(category: @dining, month: @month).update_columns(budgeted: (2**63) - 1)
    before = @groceries.month_category_for(@month).budgeted
    error = assert_raises(MoneyMove::Refused) do
      MoneyMove.move!(budget: @budget, source: @groceries, destination: @dining, month: @month, amount: 30_000, user: @user)
    end
    assert_equal "That amount is too large.", error.message
    assert_equal before, MonthCategory.find_by(category: @groceries, month: @month).budgeted
  end

  test "[engineering] a typed amount past the storage limit is refused on the plan page, also with a dated target on it" do
    @dining.update!(goal_type: "TBD", goal_target: 50_000, goal_target_date: @month.next_month.end_of_month)
    MonthCategory.find_or_create_by!(category: @groceries, month: @month).update_columns(budgeted: (2**63) - 1)
    [ "-5", "9223372036854775.808" ].each do |text|
      patch assign_users_budget_category_path(@budget.public_id, @groceries.public_id), params: { assigned: { amount: text } }
      assert_response :unprocessable_entity
      assert_match(/Nothing was changed\./, css_select("[role=alert]").map(&:text).join(" "))
      assert_equal (2**63) - 1, MonthCategory.find_by(category: @groceries, month: @month).budgeted
    end
  end

  test "the page's query count does not grow with the destinations" do
    path = move_users_budget_category_path(@budget.public_id, @groceries.public_id)
    get path
    few = count_queries { get path }
    8.times { |i| @groceries.category_group.categories.create!(budget: @budget, name: "Extra #{i}") }
    assert_equal few, count_queries { get path }
  end

  test "assign, move and cover leave Undo steps that survive the redirect and are cleared by a reload" do
    @budget.transactions.create!(account: @account, date: @month, amount: -10_000, category: @dining).apply_amounts!(1)
    undo_path = users_budget_undo_path(@budget.public_id)
    patch assign_users_budget_category_path(@budget.public_id, @dining.public_id), params: { assigned: { amount: "5" } }
    assert_redirected_to users_budget_path(@budget.public_id)
    follow_redirect!
    assert_select "form[action=?] button:not([disabled])", undo_path, text: "Undo"
    get users_budget_path(@budget.public_id)
    assert_select "form[action=?] button[disabled]", undo_path, text: "Undo"

    # assign 7.00, move 30.00, assign 1.00 (overspent by 9.00), cover it
    patch assign_users_budget_category_path(@budget.public_id, @dining.public_id), params: { assigned: { amount: "7" } }
    follow_redirect!
    post move_users_budget_category_path(@budget.public_id, @groceries.public_id), params: move_params("30", @dining)
    follow_redirect!
    patch assign_users_budget_category_path(@budget.public_id, @dining.public_id), params: { assigned: { amount: "1" } }
    follow_redirect!
    post cover_users_budget_category_path(@budget.public_id, @dining.public_id), params: { source_id: @groceries.public_id, expected_deficit: 9_000 }
    assert_redirected_to users_budget_path(@budget.public_id)
    assert_equal [ 61_000, 10_000 ], [ figures(@groceries)[0], figures(@dining)[0] ]

    4.times { post users_budget_undo_path(@budget.public_id) }
    assert_equal [ 100_000, 5_000 ], [ figures(@groceries)[0], figures(@dining)[0] ]
    4.times { post users_budget_redo_path(@budget.public_id) }
    assert_equal [ 61_000, 10_000 ], [ figures(@groceries)[0], figures(@dining)[0] ]
  end

  private
    def count_queries(&block)
      count = 0
      ActiveSupport::Notifications.subscribed(->(*, payload) { count += 1 unless payload[:cached] || payload[:name] == "SCHEMA" }, "sql.active_record", &block)
      count
    end

    def move_params(amount, destination)
      { month: @month.iso8601, amount: amount, destination_id: destination.respond_to?(:public_id) ? destination.public_id : destination }
    end

    def figures(category)
      data = CategorySerializer.as_json(category.reload, month: @month)
      [ data[:budgeted], data[:activity], data[:balance] ]
    end

    def rta_now = MonthSerializer.summary_as_json(@budget, @month)[:to_be_budgeted]

    def snapshot
      [ MonthCategory.order(:id).map(&:attributes), @budget.money_movements.count, @account.reload.balance, UndoStep.count ]
    end
end
