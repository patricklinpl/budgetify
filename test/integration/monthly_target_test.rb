require "test_helper"

# Monthly target (#58 TARGET-01, TARGET-04 delete, partial). Refill up to,
# weekly/yearly/custom targets, snoozing and funding modes are U in the audit
# and are not built or asserted here.
class MonthlyTargetTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(email_address: "target@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Target plan")
    group = @budget.category_groups.create!(name: "Everyday")
    @cat = group.categories.create!(budget: @budget, name: "Groceries")
    @month = Date.current.beginning_of_month
    @path = ->(action) { send("#{action}_users_budget_category_path", @budget.public_id, @cat.public_id) }
  end

  def assigned
    @cat.reload.month_category_for(@month).budgeted.to_i
  end

  test "reference vector: monthly 200 at assigned 125 shows 75 remaining and assigning it gives 200" do
    patch @path.call(:target_update), params: { target: { amount: "200" } }
    assert_redirected_to @path.call(:target)
    MonthAssignment.set!(budget: @budget, category: @cat, month: @month, amount: 125_000, user: @user)
    get @path.call(:target)
    assert_select "p", text: /Target: \$200\.00 every month.*assigned \$125\.00, remaining \$75\.00\./
    assert_select "button", text: "Assign remaining $75.00"
    post @path.call(:target_assign), params: { expected_remaining: 75_000 }
    assert_redirected_to users_budget_path(@budget.public_id)
    assert_equal 200_000, assigned
    assert_equal 1, @budget.money_movements.where(to_category: @cat, amount: 75_000).count
    get @path.call(:target)
    assert_select "p", text: /nothing remaining/
    assert_select "button", text: /Assign remaining/, count: 0
  end

  # The captured repeating save uses NEED/cadence 1/frequency 2 and false
  # for needs-whole. Exact one-time Fill and older dated targets differ.
  test "explicit repeating by date stores the captured target fields" do
    due = Date.current.next_month.end_of_month
    patch @path.call(:target_update), params: { target: { amount: "200", cadence: "custom", custom_mode: "fill_up", custom_date: due.iso8601, repeat: "1", repeat_interval: "2" } }
    assert_redirected_to @path.call(:target)
    @cat.reload
    assert_equal [ "NEED", 1, 2, false, due, 200_000 ], [ @cat.goal_type, @cat.goal_cadence, @cat.goal_cadence_frequency, @cat.goal_needs_whole_amount, @cat.goal_target_date, @cat.goal_target ]
    assert_nil @cat.goal_day
  end

  test "invalid date and repeat submissions leave the target and movement history unchanged" do
    due = Date.current.next_month.end_of_month
    patch @path.call(:target_update), params: { target: { amount: "200" } }
    initial = @cat.reload.attributes.slice(*MonthlyTarget::CONFIG_FIELDS)
    cases = [
      [ { custom_date: "31/12/2026" }, /valid date/ ],
      [ { custom_date: "2026-02-30" }, /valid date/ ],
      [ { custom_date: nil }, /valid date/ ],
      [ { custom_date: Date.yesterday.iso8601 }, /today or a later date/ ],
      [ { repeat_interval: "1" }, /months between repeats/ ],
      [ { repeat_interval: "100" }, /months between repeats/ ],
      [ { repeat_interval: "abc" }, /months between repeats/ ],
      [ { cadence: "bogus" }, /Choose how often/ ],
      [ { cadence: "weekly", weekday: "" }, /Choose a day of the week/ ],
      [ { custom_mode: "other" }, /Choose set aside, fill up to/ ]
    ]
    assert_no_difference [ "MoneyMovement.count", "UndoStep.count" ] do
      cases.each do |overrides, error|
        payload = { amount: "300", cadence: "custom", custom_mode: "fill_up", custom_date: due.iso8601, repeat: "1", repeat_interval: "2" }.merge(overrides)
        patch @path.call(:target_update), params: { target: payload }
        assert_response :unprocessable_entity
        assert_select "[role=alert]", text: error
        assert_equal initial, @cat.reload.attributes.slice(*MonthlyTarget::CONFIG_FIELDS)
      end
    end
  end

  test "one-time Fill and other legacy dated targets keep the existing grid and Auto-Assign needs" do
    travel_to Date.new(2026, 11, 23) do
      nov = Date.current.beginning_of_month
      due = Date.new(2026, 12, 31)
      Account.open!(budget: @budget, attributes: { "name" => "TEST Cash", "type" => "checking", "balance" => 400_000, "date" => nov.iso8601 })
      MonthAssignment.set!(budget: @budget, category: @cat, month: nov, amount: 56_790, user: @user)
      [ [ "NEED", 0, false ], [ "TBD", nil, nil ] ].each do |type, cadence, needs_whole|
        @cat.update!(goal_type: type, goal_cadence: cadence, goal_needs_whole_amount: needs_whole, goal_target: 200_000, goal_target_date: due)
        assert_equal 43_210, MonthlyTarget.auto_need(@cat, nov)
        assert_equal 143_210, MonthlyTarget.auto_need(@cat, due.beginning_of_month)
        get @path.call(:target)
        assert_select "input[name='target[cadence]'][value=custom][checked]", count: 1
        assert_select "input#target_custom_date[value='#{due.iso8601}']", count: 1
        get users_budget_path(@budget.public_id)
        assert_select ".budget-grid__need-text", text: /\$43\.21 more needed this month/
        assert_equal 43_210, AutoAssign.underfunded_total(@budget, month: nov)
        assert_equal 43_210, AutoAssign.build(@budget, "underfunded", month: nov).lines.find { |line| line.category == @cat }.delta
      end
    end
  end

  test "November installment and To Go are separate and the December due-month preview is read-only" do
    travel_to Date.new(2026, 11, 23) do
      nov = Date.current.beginning_of_month
      due = Date.new(2026, 12, 31)
      Account.open!(budget: @budget, attributes: { "name" => "TEST Cash", "type" => "checking", "balance" => 400_000, "date" => nov.iso8601 })
      MonthAssignment.set!(budget: @budget, category: @cat, month: nov, amount: 56_790, user: @user)
      MonthlyTarget.set_repeating_dated!(@cat, 200_000, date: due, month: nov, repeat_interval: 2)
      get @path.call(:target)
      assert_select "p", text: /Refill Up to \$200\.00 Every 2 Months By Dec 31 2026/
      assert_select "p", text: /funded \$56\.79, to go \$143\.21.*28% funded.*Assign \$43\.21 more this month/m
      assert_select "form[action=?]", @path.call(:target_assign), count: 0
      get users_budget_path(@budget.public_id)
      assert_select ".budget-grid__need-text", text: /\$43\.21 more needed this month/
      assert_equal 43_210, AutoAssign.underfunded_total(@budget, month: nov)
      assert_no_difference [ "MonthCategory.count", "MoneyMovement.count", "UndoStep.count" ] do
        get users_budget_path(@budget.public_id, month: "2026-12")
        assert_response :success
        assert_select "h2", "December 2026 preview"
        assert_select "[data-snapshot-category='#{@cat.public_id}'] [data-label=Available]", "$56.79"
        assert_select "[data-snapshot-category='#{@cat.public_id}'] .budget-grid__need-text", "$143.21 needed by Dec 31 2026"
        # [engineering] #409: December is next month here, so its Assigned editors are the only forms.
        assert_select "section.budget-grid form:not(.budget-grid__assigned), section.budget-grid button:not([data-assigned-editor-target]):not([data-testid=ready-breakdown-trigger])", count: 0
        get users_budget_auto_assign_path(@budget.public_id, kind: "underfunded")
        assert_select "td", text: "+$43.21"
      end
      assert_equal 0, MonthlyTarget.auto_need(@cat, due.beginning_of_month), "a preview is not an assignable period"
      digest = css_select("input[name=digest]").first["value"]
      assert_difference -> { @budget.money_movements.count }, 1 do
        post users_budget_auto_assign_path(@budget.public_id), params: { kind: "underfunded", digest: digest }
        assert_redirected_to users_budget_path(@budget.public_id)
      end
      assert_equal 100_000, @cat.reload.month_category_for(nov).budgeted
    end
  end

  test "past the saved due date the app shows an unavailable state and does not advance or auto assign" do
    due = Date.new(2026, 12, 15)
    travel_to Date.new(2026, 11, 23) do
      MonthlyTarget.set_repeating_dated!(@cat, 200_000, date: due, month: Date.current.beginning_of_month, repeat_interval: 2)
      MonthAssignment.set!(budget: @budget, category: @cat, month: Date.current.beginning_of_month, amount: 56_790, user: @user)
    end
    travel_to Date.new(2026, 12, 16) do
      assert_no_difference [ "MoneyMovement.count", "UndoStep.count" ] do
        get @path.call(:target)
        assert_select "p", text: /saved due date has passed.*next repeat isn't calculated/
        assert_select "p", text: /% funded|nothing remaining/, count: 0
        get users_budget_path(@budget.public_id)
        assert_select ".budget-grid__need-text", text: /saved due date has passed/
        assert_select ".data-table__row:has([data-testid='assigned-editor-#{@cat.public_id}']) [data-label=Available] .status-pill", count: 0
      end
      assert_equal 0, AutoAssign.underfunded_total(@budget)
      assert_equal [ due, 2 ], [ @cat.reload.goal_target_date, @cat.goal_cadence_frequency ]
    end
  end

  test "a stale or missing expected amount is refused and nothing changes" do
    patch @path.call(:target_update), params: { target: { amount: "200" } }
    MonthAssignment.set!(budget: @budget, category: @cat, month: @month, amount: 125_000, user: @user)
    post @path.call(:target_assign), params: { expected_remaining: 50_000 }
    assert_response :unprocessable_entity
    assert_select "[role=alert]", text: /remaining amount changed.*Nothing was changed/
    post @path.call(:target_assign), params: {}
    assert_response :unprocessable_entity
    assert_equal 125_000, assigned
  end

  test "invalid, zero and negative amounts are rejected with the typed text kept" do
    [ "abc", "0", "-5", "1.005", "" ].each do |text|
      patch @path.call(:target_update), params: { target: { amount: text } }
      assert_response :unprocessable_entity, text
      assert_select "[role=alert]", text: /Nothing was changed/
    end
    patch @path.call(:target_update), params: { target: { amount: "1.005" } }
    assert_select "input#target_amount[value='1.005']"
    assert_nil @cat.reload.goal_target
  end

  test "a target above the display digits keeps its exact value" do
    patch @path.call(:target_update), params: { target: { amount: "200.25" } }
    assert_equal 200_250, @cat.reload.goal_target
    assert_equal "NEED", @cat.goal_type
    assert_equal 1, @cat.goal_cadence
  end

  test "remove returns to create, keeps assigned, and another kind of target is not replaced" do
    patch @path.call(:target_update), params: { target: { amount: "200" } }
    MonthAssignment.set!(budget: @budget, category: @cat, month: @month, amount: 50_000, user: @user)
    delete @path.call(:target_destroy)
    assert_redirected_to @path.call(:target)
    assert_nil @cat.reload.goal_target
    assert_nil @cat.goal_type
    assert_equal 50_000, assigned
    get @path.call(:target)
    assert_select "p", text: "This category has no target."
    assert_select "button", text: "Create target"

    # [engineering] a weekly target without a day is shown only, so it is not replaced here.
    @cat.update!(goal_type: "NEED", goal_cadence: 2, goal_cadence_frequency: 1, goal_target: 300_000)
    patch @path.call(:target_update), params: { target: { amount: "200" } }
    assert_response :unprocessable_entity
    assert_equal 300_000, @cat.reload.goal_target
    get @path.call(:target)
    assert_select "button", text: "Create target", count: 0
    assert_select "button", text: "Remove target"
  end

  test "another user's category and payment categories are not reachable" do
    other = PlanLifecycle.create_plan(User.create!(email_address: "o-target@example.com", password: "password123"), name: "Theirs")
    get target_users_budget_category_path(other.public_id, @cat.public_id)
    assert_response :not_found
    get target_users_budget_category_path(@budget.public_id, "nope")
    assert_response :not_found
  end
end
