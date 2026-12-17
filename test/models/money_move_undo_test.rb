require "test_helper"

# Undo and Redo of assigning, moving and covering (#408).
# [reference] fixtures/undocumented/assignments/undo/{undo,redo}_{move_money,cover_overspending}.json.
# [engineering] the typed Assigned case, the guards and the ledger shape;
# [unverified] Undo of a typed Assigned amount is not in the recording.
# Synthetic data.
class MoneyMoveUndoTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email_address: "move-undo@example.com", password: "password123")
    @budget = PlanLifecycle.create_plan(@user, name: "Move undo plan")
    @groceries = @budget.categories.find_by!(name: "Groceries")
    @dining = @budget.categories.find_by!(name: "Dining out")
    @month = Date.current.beginning_of_month
    @account = @budget.accounts.create!(name: "Checking", type: "checking", balance: 1_000_000)
    @history = UndoHistory.new(user: @user, budget: @budget, session_key: "s1", token: "tok")
    MonthAssignment.set!(budget: @budget, category: @groceries, month: @month, amount: 100_000, user: @user)
  end

  test "[reference] Undo of a move restores 100/0 and Redo applies 70/30 again, nothing else changes" do
    rta = rta_now
    balance = @account.reload.balance
    move(30_000)
    assert_equal [ 70_000, 30_000 ], assigned

    movements = @budget.money_movements.count
    @history.undo!
    assert_equal [ 100_000, 0 ], assigned
    assert_equal movements + 1, @budget.money_movements.count, "Undo adds one ledger row (destination to source) and deletes none"
    back = @budget.money_movements.order(:id).last
    assert_equal [ @dining.id, @groceries.id, 30_000 ], [ back.from_category_id, back.to_category_id, back.amount ]
    assert_equal rta, rta_now
    assert_equal balance, @account.reload.balance

    @history.redo!
    assert_equal [ 70_000, 30_000 ], assigned
    assert_equal rta, rta_now
    assert_equal [ 0, 0 ], activity
  end

  test "[reference] Undo of a cover restores both assignments and Redo covers again" do
    spend(@dining, 10_000)
    CoverOverspending.cover!(budget: @budget, target: @dining, source: @groceries, month: @month, user: @user, expected_deficit: 10_000, history: @history)
    assert_equal [ 90_000, 10_000 ], assigned
    @history.undo!
    assert_equal [ 100_000, 0 ], assigned
    assert_equal(-10_000, balance(@dining))
    @history.redo!
    assert_equal [ 90_000, 10_000 ], assigned
    assert_equal 0, balance(@dining)
  end

  test "[unverified] a typed Assigned amount is undoable and redoable, with one ledger row each way" do
    MoneyMove.assign!(budget: @budget, category: @dining, month: @month, amount: 25_000, user: @user, history: @history)
    rta = rta_now
    @history.undo!
    assert_equal [ 100_000, 0 ], assigned
    assert_equal rta + 25_000, rta_now
    @history.redo!
    assert_equal [ 100_000, 25_000 ], assigned
    assert_equal rta, rta_now
  end

  test "moving to Ready to Assign is undoable with set!" do
    rta = rta_now
    MoneyMove.move!(budget: @budget, source: @groceries, destination: MoneyMove::READY_TO_ASSIGN, month: @month, amount: 40_000, user: @user, history: @history)
    assert_equal rta + 40_000, rta_now
    @history.undo!
    assert_equal rta, rta_now
    assert_equal 100_000, assigned.first
  end

  test "an assignment that changes nothing records no step and keeps the Redo steps" do
    move(30_000)
    @history.undo!
    steps = UndoStep.count
    MoneyMove.assign!(budget: @budget, category: @groceries, month: @month, amount: 100_000, user: @user, history: @history)
    assert_equal steps, UndoStep.count
    assert_predicate @history, :can_redo?
  end

  test "a refused write records nothing" do
    assert_raises(MoneyMove::Refused) { move(150_000) }
    assert_equal 0, UndoStep.count
    assert_equal [ 100_000, 0 ], assigned
  end

  test "Undo is refused, writing nothing, after the amount changed elsewhere" do
    move(30_000)
    MonthAssignment.set!(budget: @budget, category: @dining, month: @month, amount: 31_000, user: @user)
    assert_refused_unchanged { @history.undo! }
  end

  test "Undo is refused after a category was deleted" do
    move(30_000)
    @dining.update!(deleted: true)
    assert_refused_unchanged { @history.undo! }
  end

  test "Undo is refused after the month changed" do
    move(30_000)
    travel_to(@month.next_month + 3.days) do
      assert_refused_unchanged { @history.undo! }
    end
  end

  test "Redo is refused after the amount changed elsewhere" do
    move(30_000)
    @history.undo!
    MonthAssignment.set!(budget: @budget, category: @groceries, month: @month, amount: 99_000, user: @user)
    assert_refused_unchanged { @history.redo! }
  end

  test "Undo still works after a new transaction in the category, and may leave it overspent" do
    move(30_000)
    spend(@dining, 20_000)
    @history.undo!
    assert_equal [ 100_000, 0 ], assigned
    assert_equal(-20_000, balance(@dining))
  end

  test "a category hidden since is still written back" do
    move(30_000)
    @dining.update!(hidden: true)
    @history.undo!
    assert_equal [ 100_000, 0 ], assigned
  end

  test "mixed order: assign, move, cover, three Undos and three Redos give the exact earlier states" do
    states = [ assigned ]
    MoneyMove.assign!(budget: @budget, category: @dining, month: @month, amount: 5_000, user: @user, history: @history)
    states << assigned
    move(30_000)
    states << assigned
    spend(@dining, 50_000)
    CoverOverspending.cover!(budget: @budget, target: @dining, source: @groceries, month: @month, user: @user, expected_deficit: 15_000, history: @history)
    states << assigned
    after = [ assigned, rta_now ]

    3.times { |i| @history.undo!; assert_equal states[2 - i], assigned }
    3.times { |i| @history.redo!; assert_equal states[i + 1], assigned }
    assert_equal after, [ assigned, rta_now ]
  end

  private
    def move(amount)
      MoneyMove.move!(budget: @budget, source: @groceries, destination: @dining, month: @month, amount: amount, user: @user, history: @history)
    end

    def spend(category, amount)
      @budget.transactions.create!(account: @account, date: @month, amount: -amount, category: category).apply_amounts!(1)
    end

    def assigned = [ @groceries, @dining ].map { |c| MonthCategory.uncached { MonthCategory.find_by(category_id: c.id, month: @month)&.budgeted.to_i } }
    def activity = [ @groceries, @dining ].map { |c| CategorySerializer.as_json(c.reload, month: @month)[:activity] }
    def balance(category) = CategorySerializer.as_json(category.reload, month: @month)[:balance]
    def rta_now = MonthSerializer.summary_as_json(@budget, @month)[:to_be_budgeted]

    def assert_refused_unchanged
      before = [ MonthCategory.order(:id).map(&:attributes), MoneyMovement.count, UndoStep.order(:id).map(&:undone) ]
      error = assert_raises(UndoHistory::Refused) { yield }
      assert_equal UndoHistory::ASSIGN_STALE, error.message
      assert_equal before, [ MonthCategory.order(:id).map(&:attributes), MoneyMovement.count, UndoStep.order(:id).map(&:undone) ]
    end
end
