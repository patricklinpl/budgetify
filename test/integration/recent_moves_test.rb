require "test_helper"

# Recent Moves (#57 MONEY-03): a read-only list of the plan's money movements.
class RecentMovesTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(email_address: "moves@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Moves plan")
    group = @budget.category_groups.create!(name: "Everyday")
    @a = group.categories.create!(budget: @budget, name: "Alpha")
    @b = group.categories.create!(budget: @budget, name: "Beta")
    @month = Date.current.beginning_of_month
  end

  test "lists assignments, removals and category moves newest first with month, amount and actor" do
    MonthAssignment.set!(budget: @budget, category: @a, month: @month, amount: 150_000, user: @user)
    MonthAssignment.set!(budget: @budget, category: @a, month: @month, amount: 50_000, user: @user)
    @budget.money_movements.create!(month: @month, moved_at: Time.current + 1, performed_by_user: @user, from_category: @a, to_category: @b, amount: 12_345)
    get moves_users_budget_path(@budget.public_id)
    assert_response :success
    rows = css_select("table[aria-label='Recent Moves'] tbody tr").map { |row| row.text.squish }
    assert_equal 3, rows.size
    assert_match(/Moved: Alpha to Beta .*\$12.35 exact 12\.345 moves@example\.com/, rows[0])
    assert_match(/Removed: Alpha .*\$100\.00 moves@example\.com/, rows[1])
    assert_match(/Assigned: Alpha .*\$150\.00 moves@example\.com/, rows[2])
    assert_select "td", text: @month.strftime("%B %Y"), minimum: 3
    get users_budget_path(@budget.public_id)
    assert_select "a.shell-button[href='#{moves_users_budget_path(@budget.public_id)}']", text: "Recent Moves"
  end

  test "an empty plan says so, and another user's plan is not reachable" do
    get moves_users_budget_path(@budget.public_id)
    assert_response :success
    assert_select "p", text: "No money has been moved yet."
    other = PlanLifecycle.create_plan(User.create!(email_address: "o-moves@example.com", password: "password123"), name: "Theirs")
    get moves_users_budget_path(other.public_id)
    assert_response :not_found
  end

  test "deleted movements are not listed" do
    MonthAssignment.set!(budget: @budget, category: @a, month: @month, amount: 5_000, user: @user)
    @budget.money_movements.update_all(deleted: true)
    get moves_users_budget_path(@budget.public_id)
    assert_select "p", text: "No money has been moved yet."
  end

  test "times are labelled UTC and the footer says whether the list is complete" do
    at = Time.utc(2026, 3, 4, 15, 30)
    @budget.money_movements.create!(month: @month, moved_at: at, performed_by_user: @user, to_category: @a, amount: 1_000)
    get moves_users_budget_path(@budget.public_id)
    assert_select "th", text: "When (UTC)"
    assert_select "td[data-label='When (UTC)']", text: "2026-03-04 15:30"
    assert_select "p", text: "Showing all 1 move. Times are in UTC."
    100.times { |i| @budget.money_movements.create!(month: @month, moved_at: at + i + 1, performed_by_user: @user, to_category: @a, amount: 1_000) }
    get moves_users_budget_path(@budget.public_id)
    assert_equal 100, css_select("tbody tr").size
    assert_select "p", text: "Showing the 100 newest of 101 moves. Older moves are not listed. Times are in UTC."
    @budget.money_movements.create!(month: @month, moved_at: at - 1, from_category: @a, to_category: @b, amount: 2_000)
    get moves_users_budget_path(@budget.public_id, kind: "moved")
    assert_equal [ "Moved: Alpha to Beta" ], move_labels
    assert_select "p", text: "Showing all 1 move. Times are in UTC."
  end

  test "types partition live entries including removals from deleted categories" do
    removed = @budget.categories.find_by!(name: "Groceries")
    removed.update!(deleted: true)
    [ [ nil, @a ], [ @a, nil ], [ @a, @b ], [ removed, nil ] ].each do |from, to|
      @budget.money_movements.create!(month: @month, moved_at: @month, from_category: from, to_category: to, amount: 1_000)
    end
    get moves_users_budget_path(@budget.public_id, kind: "moved")
    assert_select "nav[aria-label='Move type'] a[aria-current=page]", text: "Moved"
    assert_equal [ "Removed: deleted category", "Moved: Alpha to Beta" ], move_labels
    get moves_users_budget_path(@budget.public_id, kind: "assigned")
    assert_equal [ "Removed: Alpha", "Assigned: Alpha" ], move_labels
    get moves_users_budget_path(@budget.public_id, kind: "all")
    assert_equal 4, move_labels.size
  end

  test "actor and type intersect without exposing other plans or changing money" do
    guest = users(:two)
    outsider = users(:one)
    other = PlanLifecycle.create_plan(outsider, name: "Separate")
    MonthAssignment.set!(budget: other, category: other.categories.find_by!(name: "Groceries"), month: @month, amount: 7_000, user: outsider)
    MonthAssignment.set!(budget: @budget, category: @a, month: @month, amount: 10_000, user: @user)
    MonthAssignment.set!(budget: @budget, category: @b, month: @month, amount: 20_000, user: guest)
    MoneyMove.move!(budget: @budget, source: @a, destination: @b, month: @month, amount: 1_000, user: @user)
    @budget.money_movements.create!(month: @month, performed_by_user: outsider, amount: 7_000, deleted: true)
    before = @budget.money_movements.order(:id).map(&:attributes)
    get moves_users_budget_path(@budget.public_id, actor: guest.public_id, kind: "assigned")
    assert_equal [ "Assigned: Beta" ], move_labels
    assert_select "select#actor option[selected]", text: guest.email_address
    assert_select "select#actor option", count: 3
    assert_select "option", text: outsider.email_address, count: 0
    get moves_users_budget_path(@budget.public_id, actor: guest.public_id, kind: "moved")
    assert_select "[role=status]", text: "No moves match these filters."
    get moves_users_budget_path(@budget.public_id, actor: outsider.public_id)
    assert_empty move_labels
    assert_select "option", text: outsider.email_address, count: 0
    get moves_users_budget_path(@budget.public_id)
    assert_equal 3, move_labels.size
    assert_equal before, @budget.money_movements.order(:id).map(&:attributes)
    assert_equal [ 9_000, 21_000 ], [ @a, @b ].map { |c| c.month_category_for(@month).budgeted }
  end

  private
    def move_labels
      css_select("td[data-label=Move]").map { |cell| cell.text.squish }
    end
end
