require "test_helper"

# Reordering groups and categories, and moving a category to another group
# (#411). Synthetic data. Tags: [reference] observed in
# fixtures/undocumented/categories, [engineering] our choice.
class PlanOrderTest < ActiveSupport::TestCase
  setup do
    travel_to Time.zone.local(2026, 12, 15, 12)
    @user = User.create!(email_address: "plan-order@example.com", password: "password123")
    @user2 = User.create!(email_address: "plan-order-2@example.com", password: "password123")
    @plan = @user.budgets.create!(name: "Order plan")
    @month = Date.current.beginning_of_month
    @checking = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 1_000_000 })
    @card = Account.open!(budget: @plan, attributes: { "name" => "Visa", "type" => "creditCard", "balance" => 0 })
    @cards = @plan.category_groups.find_by!(name: Budget::CREDIT_CARD_PAYMENTS_GROUP_NAME)
    @bills = group("Bills", "Rent", "Phone", "Utilities")
    @needs = group("Needs", "Groceries", "Transportation", "Health", "Emergency fund")
    @wants = group("Wants", "Dining out", "Entertainment", "Vacation", "Stuff")
    @history = UndoHistory.new(user: @user, budget: @plan, session_key: "s1", token: "tok")
  end

  teardown { travel_back }

  def group(name, *categories)
    @plan.category_groups.create!(name: name).tap { |g| categories.each { |c| g.categories.create!(budget: @plan, name: c) } }
  end

  def cat(name) = @plan.categories.not_deleted.find_by!(name: name)
  def names(group) = Category.not_deleted.where(category_group_id: group.id).in_plan_order.pluck(:name)
  def group_names = @plan.category_groups.not_deleted.where(internal: false).in_plan_order.pluck(:name)
  def move(name, to, before = nil, history: nil) = PlanOrder.move_category!(cat(name), group: to, before: before && cat(before), history: history)
  def refused(message = nil, &block) = assert_raises(PlanOrder::Refused, &block).tap { |e| assert_equal message, e.message if message }

  def assign(name, amount, month: @month) = MonthAssignment.set!(budget: @plan, category: cat(name), month: month, amount: amount, user: @user)

  # Every figure a move must leave alone.
  def figures
    funding = CreditCardFunding.new(@plan)
    months = (0..2).map { |n| @month.next_month(n) }
    categories = @plan.categories.not_deleted.order(:id).to_h do |c|
      [ c.name, months.map { |m| CategorySerializer.as_json(c, month: m, funding: funding).slice(:budgeted, :activity, :balance) } ]
    end
    { ready: months.map { |m| ReadyToAssign.for(@plan, m).total }, categories: categories,
      accounts: @plan.accounts.order(:id).pluck(:name, :balance, :cleared_balance), movements: MoneyMovement.where(budget_id: @plan.id).count,
      transactions: Transaction.where(budget_id: @plan.id).order(:id).pluck(:id, :amount, :category_id, :deleted),
      subs: SubTransaction.order(:id).pluck(:id, :amount, :category_id),
      schedules: @plan.scheduled_transactions.order(:id).pluck(:id, :amount, :category_id),
      months: MonthCategory.where(category_id: @plan.categories.select(:id)).order(:id).pluck(:category_id, :month, :budgeted, :activity) }
  end

  def group_total(group) = PlanGrid.build(@plan, show_hidden: true).first.find { |e| e[:group].id == group.id }.slice(:assigned, :activity, :available)

  # ---- [reference] recorded cases --------------------------------------

  test "[reference] a category changes place in its group and amounts stay (category_within_group, category_restore)" do
    assign("Groceries", 25_000)
    before = figures
    # [engineering] the row lands where the marker shows: in front of "Health".
    move("Groceries", @needs, "Health")
    assert_equal [ "Transportation", "Groceries", "Health", "Emergency fund" ], names(@needs)
    assert_equal before, figures
    assert_not @history.can_undo?
    move("Groceries", @needs, "Transportation")
    assert_equal [ "Groceries", "Transportation", "Health", "Emergency fund" ], names(@needs)
    # a drop after the last row is the end of the group
    move("Groceries", @needs)
    assert_equal [ "Transportation", "Health", "Emergency fund", "Groceries" ], names(@needs)
    assert_equal before, figures
  end

  test "[reference] a group changes place and amounts stay (group_reorder)" do
    assign("Vacation", 10_000)
    before = figures
    PlanOrder.move_group!(@wants, before: @bills)
    assert_equal [ Budget::CREDIT_CARD_PAYMENTS_GROUP_NAME, "Wants", "Bills", "Needs" ], group_names
    assert_equal before, figures
    assert_equal [ 1, 2, 3, 4 ], @plan.category_groups.not_deleted.where(internal: false).in_plan_order.pluck(:position)
    PlanOrder.move_group!(@wants)
    assert_equal [ Budget::CREDIT_CARD_PAYMENTS_GROUP_NAME, "Bills", "Needs", "Wants" ], group_names
  end

  test "[reference] a category dropped on the last row of another group becomes its last (move/category_to_other_group)" do
    result = move("Vacation", @needs)
    assert result[:moved]
    assert_equal [ "Groceries", "Transportation", "Health", "Emergency fund", "Vacation" ], names(@needs)
    assert_equal [ "Dining out", "Entertainment", "Stuff" ], names(@wants)
    assert_equal [ 1, 2, 3, 4, 5 ], Category.where(category_group_id: @needs.id).in_plan_order.pluck(:position)
    assert_equal @needs.id, cat("Vacation").category_group_id
  end

  test "[reference] assigned, activity and available go with the category; Ready to Assign stays (move/category_with_history_to_other_group)" do
    assign("Vacation", 10_000)
    assert_equal({ assigned: 10_000, activity: 0, available: 10_000 }, group_total(@wants))
    assert_equal({ assigned: 0, activity: 0, available: 0 }, group_total(@needs))
    ready = ReadyToAssign.for(@plan, @month).total
    assert_equal 990_000, ready
    before = figures
    move("Vacation", @needs)
    assert_equal({ assigned: 0, activity: 0, available: 0 }, group_total(@wants))
    assert_equal({ assigned: 10_000, activity: 0, available: 10_000 }, group_total(@needs))
    assert_equal 990_000, ReadyToAssign.for(@plan, @month).total
    assert_equal before, figures
  end

  test "[reference] Undo of a move puts the category back at the top of the old group and Redo is enabled (undo_category_move)" do
    move("Vacation", @wants, "Dining out")
    assert_equal [ "Vacation", "Dining out", "Entertainment", "Stuff" ], names(@wants)
    assign("Vacation", 10_000)
    move("Vacation", @needs, "Emergency fund", history: @history)
    assert @history.can_undo?
    assert_equal [ "Groceries", "Transportation", "Health", "Vacation", "Emergency fund" ], names(@needs)
    assert_not @history.can_redo?

    assert_equal "Undid moving the category.", @history.undo!
    assert_equal [ "Vacation", "Dining out", "Entertainment", "Stuff" ], names(@wants)
    assert_equal [ "Groceries", "Transportation", "Health", "Emergency fund" ], names(@needs)
    assert @history.can_redo?
    assert_equal 10_000, cat("Vacation").month_categories.find_by(month: @month).budgeted

    assert_equal "Redid moving the category.", @history.redo!
    assert_equal [ "Groceries", "Transportation", "Health", "Vacation", "Emergency fund" ], names(@needs)
    assert_equal [ "Dining out", "Entertainment", "Stuff" ], names(@wants)
  end

  # ---- rules ------------------------------------------------------------

  test "positions 1..n are written to live rows, hidden ones included, and only changed rows are saved (knowledge)" do
    cat("Transportation").update!(hidden: true)
    knowledge = @plan.categories.where(category_group_id: @needs.id).pluck(:id, :knowledge).to_h
    move("Emergency fund", @needs, "Transportation")
    assert_equal [ "Groceries", "Emergency fund", "Transportation", "Health" ], names(@needs)
    changed = @plan.categories.where(category_group_id: @needs.id).select { |c| c.knowledge != knowledge[c.id] }.map(&:name)
    assert_equal [ "Emergency fund", "Health", "Transportation" ], changed.sort, "Groceries keeps position 1 and is not saved"
    assert_equal [ 1, 2, 3, 4 ], @plan.categories.where(category_group_id: @needs.id).order(:position).pluck(:position)
  end

  test "hidden rows in the middle keep their place among the rest" do
    cat("Transportation").update!(hidden: true)
    cat("Health").update!(hidden: true)
    # the page shows Groceries, Emergency fund; dropping Groceries at the end puts it last
    move("Groceries", @needs, nil)
    assert_equal [ "Transportation", "Health", "Emergency fund", "Groceries" ], names(@needs)
    # a row dropped in front of a shown row goes directly in front of it
    move("Dining out", @needs, "Emergency fund")
    assert_equal [ "Transportation", "Health", "Dining out", "Emergency fund", "Groceries" ], names(@needs)
    assert_equal [ true, true ], [ cat("Transportation").hidden, cat("Health").hidden ]
  end

  test "equal and empty positions are renumbered in position, id order" do
    ids = @needs.categories.order(:id).pluck(:id)
    Category.where(id: ids).update_all(position: nil)
    Category.where(id: ids.last(2)).update_all(position: 5)
    assert_equal [ "Groceries", "Transportation", "Health", "Emergency fund" ], names(@needs)
    move("Emergency fund", @needs, "Groceries")
    assert_equal [ "Emergency fund", "Groceries", "Transportation", "Health" ], names(@needs)
    assert_equal [ 1, 2, 3, 4 ], Category.where(category_group_id: @needs.id).order(:position).pluck(:position)
    # moving to where it already is writes nothing even when positions are equal
    Category.where(id: ids).update_all(position: 7)
    stamp = Category.where(id: ids).order(:id).pluck(:knowledge)
    move("Transportation", @needs, "Health")
    assert_equal stamp, Category.where(id: ids).order(:id).pluck(:knowledge)
    assert_equal [ 7 ] * 4, Category.where(id: ids).pluck(:position)
  end

  test "moving to where it already is succeeds, writes nothing and records no step" do
    stamp = @plan.reload.knowledge_counter if @plan.respond_to?(:knowledge_counter)
    result = move("Groceries", @needs, "Transportation", history: @history)
    assert_equal false, result[:changed]
    result = move("Emergency fund", @needs, nil, history: @history)
    assert_equal false, result[:changed]
    result = move("Groceries", @needs, "Groceries", history: @history)
    assert_equal false, result[:changed]
    assert_not @history.can_undo?
    assert_equal [ "Groceries", "Transportation", "Health", "Emergency fund" ], names(@needs)
    assert_equal stamp, @plan.reload.knowledge_counter if @plan.respond_to?(:knowledge_counter)
  end

  test "a request sent twice moves once and records one step" do
    2.times { move("Vacation", @needs, "Health", history: @history) }
    assert_equal [ "Groceries", "Transportation", "Vacation", "Health", "Emergency fund" ], names(@needs)
    assert_equal 1, @history.steps.count
  end

  test "a move changes no amount anywhere: transactions, splits, schedules, a target and three months of assigned" do
    writer = TransactionWriter.new(@plan)
    Transaction.transaction do
      writer.persist_new!(writer.build("account_id" => @checking.public_id, "date" => Date.current.iso8601, "amount" => -20_000,
        "payee_name" => "Shop", "cleared" => "uncleared", "category_id" => cat("Vacation").public_id))
      writer.persist_new!(writer.build("account_id" => @checking.public_id, "date" => Date.current.iso8601, "amount" => -15_000,
        "payee_name" => "Shop", "cleared" => "uncleared", "subtransactions" => [ { "amount" => -10_000, "category_id" => cat("Vacation").public_id }, { "amount" => -5_000, "category_id" => cat("Groceries").public_id } ]))
    end
    @plan.scheduled_transactions.create!(account: @checking, date_first: Date.current + 9, date_next: Date.current + 9, frequency: "monthly", amount: -7_000, category: cat("Vacation"))
    cat("Vacation").update!(goal_type: "NEED", goal_target: 50_000, goal_cadence: 1, goal_cadence_frequency: 1)
    3.times { |n| assign("Vacation", 10_000 * (n + 1), month: @month.next_month(n)) }
    assign("Groceries", 5_000)
    card_tx = writer.build("account_id" => @card.public_id, "date" => Date.current.iso8601, "amount" => -12_000, "payee_name" => "Shop", "cleared" => "uncleared", "category_id" => cat("Vacation").public_id)
    Transaction.transaction { writer.persist_new!(card_tx) }

    before = figures
    totals_before = [ group_total(@wants), group_total(@needs) ]
    target = cat("Vacation").slice(:goal_type, :goal_target, :goal_cadence)
    move("Vacation", @needs, "Transportation")
    after = figures
    assert_equal before, after
    assert_equal target, cat("Vacation").slice(:goal_type, :goal_target, :goal_cadence)
    totals_after = [ group_total(@wants), group_total(@needs) ]
    assert_not_equal totals_before, totals_after, "only the two group totals change"
    assert_equal totals_before.sum { |t| t[:assigned] }, totals_after.sum { |t| t[:assigned] }
    assert_equal 3, cat("Vacation").month_categories.where(month: [ @month, @month.next_month, @month.next_month(2) ]).count
  end

  test "saved views keep the category" do
    view = @plan.saved_views.create!(name: "Fun")
    view.saved_view_categories.create!(category: cat("Vacation"))
    move("Vacation", @needs)
    assert_equal [ cat("Vacation").id ], view.reload.saved_view_categories.pluck(:category_id)
    assert_includes SavedView.selectable_categories(@plan).pluck(:id), cat("Vacation").id
  end

  # ---- refusals ----------------------------------------------------------

  test "refuses a deleted category, group or anchor and writes nothing" do
    before = Category.order(:id).pluck(:id, :category_group_id, :position, :knowledge)
    gone = cat("Stuff")
    gone.update!(deleted: true)
    refused { PlanOrder.move_category!(gone, group: @needs) }
    refused { PlanOrder.move_category!(cat("Vacation"), group: @wants, before: gone) }
    dead = @plan.category_groups.create!(name: "Dead")
    dead.update!(deleted: true)
    refused { move("Vacation", dead) }
    refused { PlanOrder.move_group!(dead) }
    refused { PlanOrder.move_group!(@wants, before: dead) }
    assert_equal before.reject { |row| row[0] == gone.id }, Category.where.not(id: gone.id).order(:id).pluck(:id, :category_group_id, :position, :knowledge)
  end

  test "refuses internal rows and rows of another plan" do
    internal_group = @plan.category_groups.find_by!(internal: true)
    inflow = @plan.categories.find_by!(internal: true)
    refused { PlanOrder.move_category!(inflow, group: @needs) }
    refused { move("Vacation", internal_group) }
    refused { PlanOrder.move_group!(internal_group) }
    other = @user2.budgets.create!(name: "Other")
    foreign_group = other.category_groups.create!(name: "Foreign")
    foreign = foreign_group.categories.create!(budget: other, name: "Foreign cat")
    refused { move("Vacation", foreign_group) }
    refused { PlanOrder.move_category!(foreign, group: @needs) }
    refused { PlanOrder.move_category!(cat("Vacation"), group: @needs, before: foreign) }
    refused { PlanOrder.move_group!(@wants, before: foreign_group) }
    assert_equal [ "Dining out", "Entertainment", "Vacation", "Stuff" ], names(@wants)
    assert_equal [ "Foreign cat" ], foreign_group.categories.pluck(:name)
  end

  test "refuses a before row that is no longer in that group" do
    refused { move("Vacation", @needs, "Dining out") }
    assert_equal [ "Dining out", "Entertainment", "Vacation", "Stuff" ], names(@wants)
  end

  test "[engineering] a payment category stays in its own group, may change places there, and its group may be moved" do
    payment = @plan.categories.not_deleted.find_by!(payment_account_id: @card.id)
    refused { PlanOrder.move_category!(payment, group: @needs) }
    other = Account.open!(budget: @plan, attributes: { "name" => "Mastercard", "type" => "creditCard", "balance" => 0 })
    second = @plan.categories.not_deleted.find_by!(payment_account_id: other.id)
    PlanOrder.move_category!(second, group: @cards, before: payment)
    assert_equal [ second.name, payment.name ], names(@cards)
    PlanOrder.move_group!(@cards, before: @needs)
    assert_equal [ "Bills", Budget::CREDIT_CARD_PAYMENTS_GROUP_NAME, "Needs", "Wants" ], group_names
  end

  test "refuses a destination that takes no categories (Credit Card Payments) and one that has the name" do
    refused { move("Vacation", @cards) }
    @needs.categories.create!(budget: @plan, name: "vacation")
    refused(PlanOrder::NAME_TAKEN) { move("Vacation", @needs) }
    assert_equal [ "Dining out", "Entertainment", "Vacation", "Stuff" ], names(@wants)
  end

  # ---- Undo ----------------------------------------------------------------

  test "Undo puts it in front of the row that followed it, else at the same place, else at the end" do
    move("Vacation", @needs, nil, history: @history)
    # the following row is still there
    @history.undo!
    assert_equal [ "Dining out", "Entertainment", "Vacation", "Stuff" ], names(@wants)

    # the following row left the group: same place number
    @history.redo!
    move("Stuff", @needs)
    @history.undo!
    assert_equal [ "Dining out", "Entertainment", "Vacation" ], names(@wants)

    # the old group shrank below the place number: the end
    @history.redo!
    cat("Dining out").update!(category_group_id: @needs.id)
    cat("Entertainment").update!(category_group_id: @needs.id)
    @history.undo!
    assert_equal "Vacation", names(@wants).last
  end

  test "Undo after a reorder still applies: reordering records nothing and leaves older steps" do
    move("Vacation", @needs, "Emergency fund", history: @history)
    move("Groceries", @needs)
    PlanOrder.move_group!(@wants, before: @bills)
    move("Dining out", @wants)
    assert_equal 1, @history.steps.count
    @history.undo!
    assert_equal [ "Entertainment", "Vacation", "Stuff", "Dining out" ], names(@wants), "in front of the row that followed it"
    assert_not_includes names(@needs), "Vacation"
  end

  test "Undo is refused when the category moved again or was deleted, or the old group was deleted" do
    move("Vacation", @needs, nil, history: @history)
    snapshot = Category.order(:id).pluck(:id, :category_group_id, :position, :deleted)
    steps = @history.steps.pluck(:position, :undone)
    stale = "Nothing was changed: the category was moved or deleted after that step, so it cannot be applied safely."

    move("Vacation", @bills)
    after_second = Category.order(:id).pluck(:id, :category_group_id, :position, :deleted)
    error = assert_raises(UndoHistory::Refused) { @history.undo! }
    assert_equal stale, error.message
    assert_equal after_second, Category.order(:id).pluck(:id, :category_group_id, :position, :deleted)
    move("Vacation", @needs)
    assert_equal snapshot.map { |r| r[1] }, Category.order(:id).pluck(:category_group_id)

    @wants.update!(deleted: true)
    error = assert_raises(UndoHistory::Refused) { @history.undo! }
    assert_equal stale, error.message
    assert_equal steps, @history.steps.pluck(:position, :undone)
    assert_equal "Vacation", names(@needs).last

    @wants.update!(deleted: false)
    cat("Vacation").update!(deleted: true)
    assert_raises(UndoHistory::Refused) { @history.undo! }
  end

  test "Undo is refused when the old group now has another category of that name" do
    move("Vacation", @needs, nil, history: @history)
    @wants.categories.create!(budget: @plan, name: "vacation")
    error = assert_raises(UndoHistory::Refused) { @history.undo! }
    assert_equal PlanOrder::NAME_TAKEN, error.message
    assert_equal "Vacation", names(@needs).last
    assert @history.can_undo?
  end

  test "Redo is refused when the category left the group the undo put it in" do
    move("Vacation", @needs, nil, history: @history)
    @history.undo!
    move("Vacation", @bills)
    assert_raises(UndoHistory::Refused) { @history.redo! }
    assert_equal "Vacation", names(@bills).last
  end
end
