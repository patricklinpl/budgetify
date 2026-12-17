require "test_helper"

# Undo and Redo after a category or its group was deleted (#411).
# [engineering] A step that would bring a live transaction, split line, or
# assigned amount back into a deleted category is refused with nothing written,
# and the Undo and Redo steps stay as they were. Synthetic data.
class UndoDeletedCategoryTest < ActiveSupport::TestCase
  setup do
    @user = User.create!(email_address: "undo-deleted@example.com", password: "password123")
    @budget = PlanLifecycle.create_plan(@user, name: "Undo deleted plan")
    @account = @budget.accounts.create!(name: "Checking", type: "checking", balance: 1_000_000)
    @month = Date.current.beginning_of_month
    @history = UndoHistory.new(user: @user, budget: @budget, session_key: "s1", token: "tok")
    @plain = TransactionWriter.new(@budget)
    @writer = TransactionWriter.new(@budget, history: @history)
    @group = @budget.category_groups.create!(name: "Doomed group")
    @doomed = @group.categories.create!(budget: @budget, name: "Doomed")
    @other = @budget.category_groups.create!(name: "Keep group").categories.create!(budget: @budget, name: "Keep")
    @replacement = @budget.category_groups.create!(name: "Target group").categories.create!(budget: @budget, name: "Target")
  end

  def tx(writer, category, amount: -10_000, extra: {})
    Transaction.transaction do
      writer.persist_new!(writer.build({ "account_id" => @account.public_id, "date" => Date.current.iso8601, "amount" => amount,
        "payee_name" => "Shop", "cleared" => "uncleared", "category_id" => category&.public_id }.merge(extra)))
    end
  end

  def state
    [ Transaction.order(:id).map(&:attributes), SubTransaction.order(:id).map(&:attributes), MonthCategory.order(:id).map(&:attributes),
      @history.steps.order(:position).pluck(:position, :undone), @account.reload.balance ]
  end

  # Deletes the category (or its group) the step points to. With history left
  # in it, a replacement takes everything [engineering]; otherwise it goes at
  # once.
  def delete_doomed(via, with_replacement:)
    if with_replacement
      tx(@plain, @doomed, amount: -3_000)
      replacement = @replacement
    end
    if via == :group
      CategoryRemoval.delete_group!(@group, replacement: replacement, return_assigned: true, user: @user)
    else
      CategoryRemoval.delete_category!(@doomed, replacement: replacement, return_assigned: true, user: @user)
    end
  end

  def assert_refused(direction, message = UndoHistory::CATEGORY_STALE)
    before = state
    error = assert_raises(UndoHistory::Refused) { direction == :undo ? @history.undo! : @history.redo! }
    assert_equal message, error.message
    assert_equal before, state, "nothing is written and the steps stay as they were"
  end

  %i[category group].each do |via|
    [ false, true ].each do |with_replacement|
      suffix = "(#{via} deleted#{', with a replacement' if with_replacement})"

      test "Undo of deleting a transaction is refused #{suffix}" do
        t = tx(@plain, @doomed)
        Transaction.transaction { @writer.destroy!(t) }
        delete_doomed(via, with_replacement: with_replacement)
        assert_refused(:undo)
        assert t.reload.deleted
      end

      test "Undo of a recategorize is refused #{suffix}" do
        t = tx(@plain, @doomed)
        Transaction.transaction { @writer.update!(t, { "category_id" => @other.public_id }, rebuild_subs: false) }
        delete_doomed(via, with_replacement: with_replacement)
        assert_refused(:undo)
      end

      test "Undo of a split is refused #{suffix}" do
        t = tx(@plain, @doomed, amount: -30_000)
        Transaction.transaction do
          @writer.update!(t, { "category_id" => nil, "subtransactions" => [
            { "amount" => -10_000, "category_id" => @other.public_id }, { "amount" => -20_000, "category_id" => @other.public_id }
          ] }, rebuild_subs: true)
        end
        delete_doomed(via, with_replacement: with_replacement)
        assert_refused(:undo)
      end

      test "Undo of a split that put a line in the category is refused, and Redo too #{suffix}" do
        t = tx(@plain, @other, amount: -30_000)
        Transaction.transaction do
          @writer.update!(t, { "category_id" => nil, "subtransactions" => [
            { "amount" => -10_000, "category_id" => @doomed.public_id }, { "amount" => -20_000, "category_id" => @other.public_id }
          ] }, rebuild_subs: true)
        end
        @history.undo!
        delete_doomed(via, with_replacement: with_replacement)
        assert_refused(:redo)
      end

      test "Redo of an added transaction is refused #{suffix}" do
        t = tx(@writer, @doomed)
        @history.undo!
        assert t.reload.deleted
        delete_doomed(via, with_replacement: with_replacement)
        assert_refused(:redo)
        assert t.reload.deleted
      end

      test "Undo and Redo of a file import of two rows are refused #{suffix}" do
        before = UndoSnapshot.take(@budget, UndoSnapshot::Ids.new([], []))
        rows = [ tx(@plain, @doomed, amount: -1_000), tx(@plain, @doomed, amount: -2_000) ]
        after = UndoSnapshot.take(@budget, UndoSnapshot::Ids.new(rows.map(&:id).sort, []))
        @history.record!(kind: :import, before: UndoSnapshot.blank_new_rows(before, after), after: after)
        # Undo while the category is live works; the rows are gone, then it is deleted.
        @history.undo!
        delete_doomed(via, with_replacement: with_replacement)
        assert_refused(:redo)
        assert rows.all? { |row| row.reload.deleted }
      end

      test "Undo of an assigned amount is refused #{suffix}" do
        MonthAssignment.set!(budget: @budget, category: @doomed, month: @month, amount: 50_000, user: @user)
        MoneyMove.assign!(budget: @budget, category: @doomed, month: @month, amount: 60_000, user: @user, history: @history)
        delete_doomed(via, with_replacement: with_replacement)
        assert_refused(:undo, UndoHistory::ASSIGN_STALE)
      end

      test "Undo of a move is refused, and Redo too #{suffix}" do
        MonthAssignment.set!(budget: @budget, category: @doomed, month: @month, amount: 50_000, user: @user)
        MoneyMove.move!(budget: @budget, source: @doomed, destination: @other, month: @month, amount: 10_000, user: @user, history: @history)
        delete_doomed(via, with_replacement: with_replacement)
        assert_refused(:undo, UndoHistory::ASSIGN_STALE)
      end

      test "Undo of a cover is refused #{suffix}" do
        MonthAssignment.set!(budget: @budget, category: @doomed, month: @month, amount: 50_000, user: @user)
        tx(@plain, @other, amount: -10_000)
        CoverOverspending.cover!(budget: @budget, target: @other, source: @doomed, month: @month, user: @user, expected_deficit: 10_000, history: @history)
        delete_doomed(via, with_replacement: with_replacement)
        assert_refused(:undo, UndoHistory::ASSIGN_STALE)
      end
    end
  end

  test "steps that point to categories still in the plan still apply" do
    rows = Array.new(3) { tx(@writer, @other, amount: -1_000) }
    3.times { @history.undo! }
    assert rows.all? { |row| row.reload.deleted }
    3.times { @history.redo! }
    assert rows.none? { |row| row.reload.deleted }
  end
end
