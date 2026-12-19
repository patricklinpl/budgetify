require "test_helper"

# Weekly target on the target page and Undo of target changes (#58 TARGET-03).
# Reference vector: weekly 200 on Saturday in December 2026 needs 800 (four
# Saturdays: 5, 12, 19, 26); Undo restores the previous configuration without
# funding changes.
class WeeklyTargetTest < ActionDispatch::IntegrationTest
  TURBO = { "X-Turbo-Request-Id" => "t1" }.freeze

  setup do
    travel_to Date.new(2026, 12, 13)
    @user = User.create!(email_address: "weekly@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Weekly plan")
    group = @budget.category_groups.create!(name: "Everyday")
    @cat = group.categories.create!(budget: @budget, name: "Groceries")
    @month = Date.current.beginning_of_month
    @path = ->(action) { send("#{action}_users_budget_category_path", @budget.public_id, @cat.public_id) }
  end

  def save(params)
    patch @path.call(:target_update), params: { target: params }, headers: TURBO
  end

  def goal
    @cat.reload.attributes.slice("goal_type", "goal_target", "goal_cadence", "goal_cadence_frequency", "goal_day", "goal_target_date")
  end

  def assigned
    @cat.reload.month_category_for(@month).budgeted.to_i
  end

  # Created in an earlier month, so all four Saturdays count (#401).
  test "reference vector: weekly 200 on Saturday needs 800 in December 2026" do
    travel_to Date.new(2026, 11, 16)
    save(amount: "200", cadence: "weekly", weekday: "6")
    travel_to Date.new(2026, 12, 13)
    assert_redirected_to @path.call(:target)
    assert_equal({ "goal_type" => "NEED", "goal_target" => 200_000, "goal_cadence" => 2, "goal_cadence_frequency" => 1, "goal_day" => 6, "goal_target_date" => nil }, goal)
    assert_equal [ 5, 12, 19, 26 ], MonthlyTarget.weekday_dates(@month, 6).map(&:day)
    assert_equal 800_000, MonthlyTarget.weekly_month_need(@cat.reload, @month)

    get @path.call(:target)
    assert_select "p", text: "Target: $200.00 every Saturday. December 2026 has 4 Saturdays (5, 12, 19, and 26): $800.00 needed this month, assigned $0.00. $800.00 more needed this month."
    assert_select "p.shell-eyebrow", text: "Weekly target"
    assert_select "input[name='target[cadence]'][value=weekly][checked]"
    assert_select "select#target_weekday option[selected][value='6']", text: "Saturday"
    assert_select "label[for=target_amount]", text: "Set aside every week"
    assert_select "button", text: "Save target"
    assert_select "button", text: /Assign remaining/, count: 0
  end

  test "a five-weekday month needs five weeks" do
    travel_to Date.new(2026, 11, 16)
    save(amount: "10", cadence: "weekly", weekday: "2") # Tuesdays: 1, 8, 15, 22, 29
    travel_to Date.new(2026, 12, 13)
    assert_equal 50_000, MonthlyTarget.weekly_month_need(@cat.reload, @month)
    get @path.call(:target)
    assert_select "p", text: /5 Tuesdays \(1, 8, 15, 22, and 29\): \$50\.00 needed this month/
  end

  test "Undo restores the previous monthly configuration without funding changes, Redo reapplies" do
    save(amount: "150")
    MonthAssignment.set!(budget: @budget, category: @cat, month: @month, amount: 50_000, user: @user)
    monthly = goal
    movements = @budget.money_movements.count

    save(amount: "200", cadence: "weekly", weekday: "6")
    weekly = goal
    assert_equal 2, weekly["goal_cadence"]

    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_equal "Undid the target change.", flash[:undo_status]
    assert_equal monthly, goal
    assert_equal 50_000, assigned
    assert_equal movements, @budget.money_movements.count

    post users_budget_redo_path(@budget.public_id), headers: TURBO
    assert_equal "Redid the target change.", flash[:undo_status]
    assert_equal weekly, goal
    assert_equal 50_000, assigned
    assert_equal movements, @budget.money_movements.count
  end

  test "Undo of the first save returns to no target, and Undo of a removal restores it" do
    save(amount: "200", cadence: "weekly", weekday: "6")
    delete @path.call(:target_destroy), headers: TURBO
    assert_nil @cat.reload.goal_type

    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_equal 6, @cat.reload.goal_day
    assert_equal 200_000, @cat.goal_target

    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_nil @cat.reload.goal_type
    assert_nil @cat.goal_target
  end

  test "Undo is refused and changes nothing when the target changed elsewhere" do
    save(amount: "200", cadence: "weekly", weekday: "6")
    @cat.update!(goal_target: 300_000) # another tab or the API
    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_match(/target was edited/, flash[:undo_status])
    assert_equal 300_000, @cat.reload.goal_target
    assert_equal 6, @cat.goal_day
  end

  test "the Undo refusal on a deleted target page returns to the plan without changing history" do
    save(amount: "200", cadence: "weekly", weekday: "6")
    @cat.update!(deleted: true)
    before = UndoStep.order(:id).pluck(:id, :undone)

    assert_no_difference -> { @budget.money_movements.count } do
      post users_budget_undo_path(@budget.public_id), headers: TURBO.merge("HTTP_REFERER" => "http://www.example.com#{@path.call(:target)}")
    end
    assert_redirected_to users_budget_path(@budget.public_id)
    assert_equal before, UndoStep.order(:id).pluck(:id, :undone)
    assert_equal 2, @cat.reload.goal_cadence

    follow_redirect! headers: TURBO.dup
    assert_response :success
    assert_select "[role=status]", text: /category was deleted/
  end

  test "an Undo refusal can still return to a target page that exists" do
    save(amount: "200", cadence: "weekly", weekday: "6")
    @cat.update!(goal_target: 300_000)

    post users_budget_undo_path(@budget.public_id), headers: TURBO.merge("HTTP_REFERER" => "http://www.example.com#{@path.call(:target)}")
    assert_redirected_to @path.call(:target)
    assert_match(/target was edited/, flash[:undo_status])
  end

  test "a save that changes nothing records no Undo step" do
    save(amount: "200", cadence: "weekly", weekday: "6")
    assert_difference -> { UndoStep.count }, 0 do
      save(amount: "200", cadence: "weekly", weekday: "6")
    end
  end

  test "a missing or invalid day, or an unknown cadence, is refused with nothing changed" do
    save(amount: "100")
    before = goal
    [ { weekday: "" }, { weekday: "7" }, { weekday: "-1" }, { weekday: "sat" }, {} ].each do |extra|
      assert_no_difference -> { UndoStep.count } do
        save({ amount: "200", cadence: "weekly" }.merge(extra))
      end
      assert_response :unprocessable_entity
      assert_select "[role=alert]", text: "Choose a day of the week. Nothing was changed."
      assert_equal before, goal
    end
    save(amount: "200", cadence: "quarterly", weekday: "6")
    assert_response :unprocessable_entity
    assert_select "[role=alert]", text: /Choose how often the target repeats\. Nothing was changed\./
    assert_equal before, goal

    save(amount: "-5", cadence: "weekly", weekday: "6")
    assert_response :unprocessable_entity
    assert_select "select#target_weekday option[selected][value='6']"
    assert_select "input[name='target[cadence]'][value=weekly][checked]"
    assert_equal before, goal
  end

  test "weekly switches back to monthly, and another kind of target is still not replaced" do
    save(amount: "200", cadence: "weekly", weekday: "6")
    save(amount: "75", cadence: "monthly")
    assert_equal({ "goal_type" => "NEED", "goal_target" => 75_000, "goal_cadence" => 1, "goal_cadence_frequency" => 1, "goal_day" => nil, "goal_target_date" => nil }, goal)

    @cat.update!(goal_type: "NEED", goal_target: 300_000, goal_cadence: 2, goal_cadence_frequency: 1, goal_day: nil)
    save(amount: "200", cadence: "weekly", weekday: "6")
    assert_response :unprocessable_entity
    assert_equal 300_000, @cat.reload.goal_target
  end

  test "a weekly target without a day (from the API) is shown but not edited" do
    @cat.update!(goal_type: "NEED", goal_target: 10_000, goal_cadence: 2, goal_cadence_frequency: 1, goal_day: nil)
    get @path.call(:target)
    assert_select "p", text: /does not support yet/
    assert_select "input#target_amount", count: 0
  end

  test "another user's category cannot be changed" do
    other = User.create!(email_address: "other-weekly@example.com", password: "password123")
    plan = PlanLifecycle.create_plan(other, name: "Other")
    cat = plan.category_groups.create!(name: "G").categories.create!(budget: plan, name: "Theirs")
    patch target_update_users_budget_category_path(plan.public_id, cat.public_id), params: { target: { amount: "200", cadence: "weekly", weekday: "6" } }
    assert_response :not_found
    assert_nil cat.reload.goal_type
  end
end
