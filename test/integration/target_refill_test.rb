require "test_helper"

# Monthly "Refill up to" target mode (#58 TARGET-05). [reference, captured
# 2026-12-14 on the live test plan] In a current month Funded counts carried
# available plus Assigned, unclamped, ignoring current-month spending:
# carried 100/assigned 0 => Funded 100, To Go 100, 50%, "Assign $100.00 more";
# assigned 100 with 30 spent (available 70) => Funded 100 still;
# assigned 250 => "You've met your target!", Funded 250, To Go 0;
# assigned -300 => 0%, Funded -300, To Go 500, "Assign $500.00" (no "more").
# A future month ignores carryover: Funded 0, To Go the full target.
# [engineering] negative carryover and percent rounding were not probed.
class TargetRefillTest < ActionDispatch::IntegrationTest
  TURBO = { "X-Turbo-Request-Id" => "t1" }.freeze

  setup do
    travel_to Date.new(2026, 12, 14)
    @user = User.create!(email_address: "refill@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Refill plan")
    @group = @budget.category_groups.create!(name: "Everyday")
    @month = Date.current.beginning_of_month
  end

  def category(name)
    @group.categories.create!(budget: @budget, name: name)
  end

  def save(cat, params)
    patch target_update_users_budget_category_path(@budget.public_id, cat.public_id), params: { target: params }, headers: TURBO
  end

  def assign(cat, month, amount)
    MonthAssignment.set!(budget: @budget, category: cat, month: month, amount: amount, user: @user)
  end

  test "current month: Funded is carried plus Assigned, To Go floored at zero, spending ignored" do
    carry = category("Dining")
    save(carry, amount: "200", cadence: "monthly", mode: "refill")
    assert_equal false, carry.reload.goal_needs_whole_amount
    assign(carry, @month - 1.month, 100_000)
    assert_equal 100_000, MonthlyTarget.funded(carry.reload, @month)
    assert_equal 100_000, MonthlyTarget.to_go(carry, @month)
    assert_equal 100_000, MonthlyTarget.remaining(carry, @month)
    assert_equal 100_000, MonthlyTarget.auto_need(carry, @month)

    spent = category("Fun")
    save(spent, amount: "200", cadence: "monthly", mode: "refill")
    assign(spent, @month, 100_000)
    spent.month_category_for(@month).update!(activity: -30_000)
    assert_equal 100_000, MonthlyTarget.funded(spent.reload, @month), "current-month spending does not reduce Funded"
    assert_equal 100_000, MonthlyTarget.to_go(spent, @month)

    over = category("Gas")
    save(over, amount: "200", cadence: "monthly", mode: "refill")
    assign(over, @month, 250_000)
    assert_equal 250_000, MonthlyTarget.funded(over.reload, @month), "Funded is not capped at the target"
    assert_equal 0, MonthlyTarget.to_go(over, @month)
    assert_equal 0, MonthlyTarget.remaining(over, @month)

    neg = category("Clothes")
    save(neg, amount: "200", cadence: "monthly", mode: "refill")
    assign(neg, @month, -300_000)
    assert_equal(-300_000, MonthlyTarget.funded(neg.reload, @month))
    assert_equal 500_000, MonthlyTarget.to_go(neg, @month)
    assert_equal 500_000, MonthlyTarget.auto_need(neg, @month)
  end

  test "future month preview ignores carryover: Funded 0 and the full target To Go" do
    cat = category("Dining")
    save(cat, amount: "200", cadence: "monthly", mode: "refill")
    assign(cat, @month - 1.month, 100_000)
    future = @month + 1.month
    assert_equal 0, MonthlyTarget.funded(cat.reload, future)
    assert_equal 200_000, MonthlyTarget.to_go(cat, future)
  end

  test "set-aside targets are untouched and are not refill" do
    cat = category("Rent")
    save(cat, amount: "200", cadence: "monthly", mode: "set_aside")
    assert_nil cat.reload.goal_needs_whole_amount, "set aside keeps the stored nil; only Refill writes the flag"
    assign(cat, @month, 100_000)
    assert_equal 100_000, MonthlyTarget.remaining(cat.reload, @month), "set-aside remaining is target minus Assigned"
    assert_equal 0, MonthlyTarget.funded(cat, @month)
  end

  test "the target page shows the refill panel wording and figures" do
    cat = category("Dining")
    save(cat, amount: "200", cadence: "monthly", mode: "refill")
    assign(cat, @month - 1.month, 100_000)
    get target_users_budget_category_path(@budget.public_id, cat.public_id)
    assert_select "p", text: "Target: Refill up to $200.00 each month. December 2026: needed this month $200.00, funded $100.00, to go $100.00. 50% funded. Assign $100.00 more to meet your target."
    assert_select "button", text: "Assign remaining $100.00"
    assert_select "input[name='target[mode]'][value=refill][checked]"

    assign(cat, @month, 250_000)
    get target_users_budget_category_path(@budget.public_id, cat.public_id)
    assert_select "p", text: /You've met your target!/
    assert_select "button", text: /Assign remaining/, count: 0

    neg = category("Clothes")
    save(neg, amount: "200", cadence: "monthly", mode: "refill")
    assign(neg, @month, -300_000)
    get target_users_budget_category_path(@budget.public_id, neg.public_id)
    assert_select "p", text: /0% funded\. Assign \$500\.00 to meet your target\./
  end

  test "a same-mode re-save keeps a stored nil; only a deliberate switch writes the flag" do
    cat = category("Dining")
    cat.update!(goal_type: "NEED", goal_cadence: 1, goal_cadence_frequency: 1, goal_target: 150_000)
    save(cat, amount: "200", cadence: "monthly", mode: "set_aside")
    assert_nil cat.reload.goal_needs_whole_amount, "re-saving Set aside keeps the stored nil"

    save(cat, amount: "200", cadence: "monthly", mode: "refill")
    assert_equal false, cat.reload.goal_needs_whole_amount, "switching to Refill writes false"
    save(cat, amount: "200", cadence: "monthly", mode: "set_aside")
    assert_equal true, cat.reload.goal_needs_whole_amount, "switching back writes true"
    save(cat, amount: "250", cadence: "monthly", mode: "set_aside")
    assert_equal true, cat.reload.goal_needs_whole_amount
    assert_equal 250_000, cat.goal_target
  end

  test "an unknown mode is refused without changing the target" do
    cat = category("Dining")
    save(cat, amount: "200", cadence: "monthly", mode: "refill")
    before = cat.reload.attributes.slice("goal_target", "goal_needs_whole_amount")
    patch target_update_users_budget_category_path(@budget.public_id, cat.public_id), params: { target: { amount: "300", cadence: "monthly", mode: "rollover" } }, headers: TURBO
    assert_equal before, cat.reload.attributes.slice("goal_target", "goal_needs_whole_amount")
    assert_includes response.body, "Choose what happens next month."
  end

  test "Undo restores the previous mode and amount, Redo reapplies" do
    cat = category("Dining")
    save(cat, amount: "150", cadence: "monthly", mode: "set_aside")
    save(cat, amount: "200", cadence: "monthly", mode: "refill")
    assert_equal false, cat.reload.goal_needs_whole_amount

    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_equal "Undid the target change.", flash[:undo_status]
    cat.reload
    assert_nil cat.goal_needs_whole_amount
    assert_equal 150_000, cat.goal_target

    post users_budget_redo_path(@budget.public_id), headers: TURBO
    assert_equal "Redid the target change.", flash[:undo_status]
    cat.reload
    assert_equal false, cat.goal_needs_whole_amount
    assert_equal 200_000, cat.goal_target
  end
end

class TargetRefillEditorStateTest < ActionDispatch::IntegrationTest
  TURBO = { "X-Turbo-Request-Id" => "t1" }.freeze

  setup do
    travel_to Date.new(2026, 12, 14)
    @user = User.create!(email_address: "refill-editor@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Refill editor plan")
    @cat = @budget.category_groups.create!(name: "Everyday").categories.create!(budget: @budget, name: "Dining")
  end

  test "a refused amount keeps the selected mode and cadence and the label matches the mode" do
    patch target_update_users_budget_category_path(@budget.public_id, @cat.public_id),
      params: { target: { amount: "-1", cadence: "monthly", mode: "refill" } }, headers: TURBO
    assert_includes response.body, "Targets require a positive amount."
    assert_nil @cat.reload.goal_target
    assert_select "input[name='target[mode]'][value=refill][checked]"
    assert_select "input[name='target[cadence]'][value=monthly][checked]"
    assert_select "label[for=target_amount]", text: "Refill up to each month"

    patch target_update_users_budget_category_path(@budget.public_id, @cat.public_id),
      params: { target: { amount: "-1", cadence: "monthly", mode: "set_aside" } }, headers: TURBO
    assert_select "input[name='target[mode]'][value=set_aside][checked]"
    assert_select "label[for=target_amount]", text: "Set aside every month"
  end

  test "a malformed amount is refused before validation and still keeps the selected mode" do
    # Discriminating regression: a parse error returns before target fields are
    # read, which is exactly where the Refill selection used to be lost. The
    # negative-amount case above guards the later validation path instead.
    patch target_update_users_budget_category_path(@budget.public_id, @cat.public_id),
      params: { target: { amount: "abc", cadence: "monthly", mode: "refill" } }, headers: TURBO
    assert_includes response.body, "Use numbers and + - * / only"
    assert_nil @cat.reload.goal_target
    assert_select "input[name='target[mode]'][value=refill][checked]"
    assert_select "input[name='target[cadence]'][value=monthly][checked]"
    assert_select "label[for=target_amount]", text: "Refill up to each month"
  end

  test "rejected input writes nothing and the correction saves Refill with the intended amount" do
    assert_no_difference -> { @cat.reload.month_categories.count } do
      patch target_update_users_budget_category_path(@budget.public_id, @cat.public_id),
        params: { target: { amount: "-1", cadence: "monthly", mode: "refill" } }, headers: TURBO
    end
    assert_nil @cat.reload.goal_target
    assert_nil @cat.goal_needs_whole_amount

    patch target_update_users_budget_category_path(@budget.public_id, @cat.public_id),
      params: { target: { amount: "200", cadence: "monthly", mode: "refill" } }, headers: TURBO
    assert_redirected_to target_users_budget_category_path(@budget.public_id, @cat.public_id)
    @cat.reload
    assert_equal 200_000, @cat.goal_target
    assert_equal false, @cat.goal_needs_whole_amount
  end
end
