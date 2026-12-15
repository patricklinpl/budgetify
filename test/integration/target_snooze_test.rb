require "test_helper"

# #58 TARGET-02 [reference, captured 2026-12-14]: snoozing a monthly target for
# the current month treats the category as if it had no target: the grid target
# pill and the Auto-Assign Underfunded amount disappear, while the target page
# keeps showing the target and Assign stays live. The state persists; the
# Snoozed filter then lists the category. Unsnoozing restores both. The control
# is disabled in a future month; real rollover reactivation is unobserved.
class TargetSnoozeTest < ActionDispatch::IntegrationTest
  TURBO = { "X-Turbo-Request-Id" => "t1" }.freeze

  setup do
    travel_to Date.new(2026, 12, 14)
    @user = User.create!(email_address: "snooze@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Snooze plan")
    @group = @budget.category_groups.create!(name: "Everyday")
    @cat = @group.categories.create!(budget: @budget, name: "Dining", goal_type: "NEED", goal_cadence: 1, goal_cadence_frequency: 1, goal_target: 200_000)
    @month = Date.current.beginning_of_month
  end

  def snooze_path = target_snooze_users_budget_category_path(@budget.public_id, @cat.public_id)

  test "snoozing hides the grid pill and the underfunded need; the panel and assign stay live" do
    assert_equal 200_000, MonthlyTarget.auto_need(@cat, @month)
    post snooze_path, params: { snoozed: "1" }, headers: TURBO
    assert_redirected_to target_users_budget_category_path(@budget.public_id, @cat.public_id)
    assert MonthlyTarget.snoozed?(@cat.reload, @month)
    assert_equal 0, MonthlyTarget.auto_need(@cat, @month)

    get users_budget_path(@budget.public_id)
    assert_select ".budget-grid__need", count: 0

    get target_users_budget_category_path(@budget.public_id, @cat.public_id)
    assert_select "p", text: /Target: \$200\.00 every month\./
    assert_select "button", text: "Assign remaining $200.00"
    assert_select "button[aria-pressed=true]", text: "Snooze target for this month (on)"

    # The Assign affordance still works while snoozed (observed: the snoozed
    # target's Assign opens the normal assign flow).
    post target_assign_users_budget_category_path(@budget.public_id, @cat.public_id), params: { expected_remaining: "200000" }, headers: TURBO
    assert_equal 200_000, @cat.reload.month_category_for(@month).budgeted
  end

  test "unsnoozing restores the pill and the need" do
    post snooze_path, params: { snoozed: "1" }, headers: TURBO
    post snooze_path, params: { snoozed: "0" }, headers: TURBO
    assert_not MonthlyTarget.snoozed?(@cat.reload, @month)
    assert_equal 200_000, MonthlyTarget.auto_need(@cat, @month)
    get users_budget_path(@budget.public_id)
    assert_select ".budget-grid__need-text", text: "$0.00 assigned of $200.00 monthly target"
    get target_users_budget_category_path(@budget.public_id, @cat.public_id)
    assert_select "button[aria-pressed=false]", text: "Snooze target for this month"
  end

  test "Undo and Redo of the snooze toggle" do
    post snooze_path, params: { snoozed: "1" }, headers: TURBO
    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_equal "Undid the target snooze.", flash[:undo_status]
    assert_not MonthlyTarget.snoozed?(@cat.reload, @month)

    post users_budget_redo_path(@budget.public_id), headers: TURBO
    assert_equal "Redid the target snooze.", flash[:undo_status]
    assert MonthlyTarget.snoozed?(@cat.reload, @month)
  end

  test "snoozing is refused without a target and outside the current month" do
    plain = @group.categories.create!(budget: @budget, name: "Plain")
    post target_snooze_users_budget_category_path(@budget.public_id, plain.public_id), params: { snoozed: "1" }, headers: TURBO
    assert_includes response.body, "no target to snooze"

    assert_raises(MonthlyTarget::Refused) { MonthlyTarget.snooze!(@cat, month: @month + 1.month, snoozed: true) }
    assert_raises(MonthlyTarget::Refused) { MonthlyTarget.snooze!(@cat, month: @month - 1.month, snoozed: true) }
  end

  test "the flag is per month: the next month starts unsnoozed" do
    post snooze_path, params: { snoozed: "1" }, headers: TURBO
    assert MonthlyTarget.snoozed?(@cat.reload, @month)
    assert_not MonthlyTarget.snoozed?(@cat, @month + 1.month)
    assert_equal 200_000, MonthlyTarget.auto_need(@cat, @month + 1.month)
  end
end
