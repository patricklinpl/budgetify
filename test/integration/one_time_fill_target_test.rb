require "test_helper"

class OneTimeFillTargetTest < ActionDispatch::IntegrationTest
  DUE = Date.new(2026, 12, 31)

  test "one-time Fill keeps the capture's exact storage and due-month need without an assign action" do
    travel_to Date.new(2026, 12, 14) do
      seed_target_state
      baseline = funding_state
      assert_no_difference [ "MoneyMovement.count", "MonthCategory.count", "Transaction.count" ] do
        patch update_path, params: { target: target_fields }
        assert_redirected_to target_path
        get target_path
        assert_select "p", text: /Fill Up to \$200\.00 By Dec 31 2026/
        assert_select "p", text: /funded \$56\.79, to go \$143\.21.*28% funded.*Assign \$143\.21 more this month/m
        assert_select "form[action=?]", target_assign_users_budget_category_path(@plan.public_id, @cat.public_id), count: 0
        assert_select "input[name='target[cadence]'][value=custom][checked]", count: 1
        assert_select "input[name='target[custom_mode]'][value=fill_up][checked]", count: 1
        assert_select "input#target_custom_date[value='2026-12-31']", count: 1
        assert_select "input[name='target[repeat]'][checked]", count: 0
      end
      assert_equal [ "NEED", 0, nil, false, DUE, nil, 200_000 ], @cat.reload.values_at(*%w[goal_type goal_cadence goal_cadence_frequency goal_needs_whole_amount goal_target_date goal_day goal_target])
      assert_equal baseline, funding_state
      assert_equal 46_790, CategorySerializer.as_json(@cat.reload, month: @month).fetch(:balance)
      assert_equal 143_210, MonthlyTarget.auto_need(@cat, @month)
      assert_equal 143_210, AutoAssign.underfunded_total(@plan, month: @month)
      assert_equal 143_210, AutoAssign.build(@plan, "underfunded", month: @month).lines.sole.delta
    end
  end

  test "November installment is $43.21 while To Go is $143.21" do
    travel_to Date.new(2026, 11, 23) do
      seed_target_state
      patch update_path, params: { target: target_fields }
      get target_path
      assert_select "p", text: /funded \$56\.79, to go \$143\.21.*28% funded.*Assign \$43\.21 more this month/m
      get users_budget_path(@plan.public_id)
      assert_select ".budget-grid__need-text", text: /\$43\.21 more needed this month/
      assert_equal 43_210, AutoAssign.underfunded_total(@plan)
      assert_equal 43_210, AutoAssign.build(@plan, "underfunded").lines.sole.delta
    end
  end

  test "an interval without Repeat is ignored, a bad date is refused, and carried money counts as Funded" do
    travel_to Date.new(2026, 11, 23) do
      seed_target_state
      patch update_path, params: { target: target_fields }
      before = funding_state
      # [engineering] the server reads only the fields of the chosen choices.
      patch update_path, params: { target: target_fields.merge(repeat_interval: "2") }
      assert_redirected_to target_path
      assert_nil @cat.reload.goal_cadence_frequency
      patch update_path, params: { target: target_fields.merge(custom_date: "2026-02-30") }
      assert_response :unprocessable_entity
      assert_equal DUE, @cat.reload.goal_target_date
      assert_nil @cat.goal_cadence_frequency
      assert_equal before, funding_state
      # [reference] Funded counts money carried in plus Assigned (#412 item 3).
      MonthCategory.create!(category: @cat, month: @month.prev_month, budgeted: 20_000)
      get target_path
      assert_select "p", text: /funded \$76\.79, to go \$123\.21.*38% funded/m
      assert_equal 33_210, MonthlyTarget.auto_need(@cat, @month) # (200.00 - 20.00 carried) over Nov and Dec, less 56.79
    end
  end

  private
    def seed_target_state
      @user = users(:one)
      post session_path, params: { email_address: @user.email_address, password: "password" }
      @plan = PlanLifecycle.create_plan(@user, name: "One-time Fill audit")
      @account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 990_000 })
      @cat = @plan.category_groups.create!(name: "Everyday").categories.create!(budget: @plan, name: "One-time proof")
      @month = Date.current.beginning_of_month
      MonthAssignment.set!(budget: @plan, category: @cat, month: @month, amount: 56_790, user: @user)
      writer = TransactionWriter.new(@plan)
      writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601,
        "amount" => -10_000, "payee_name" => "Store", "category_id" => @cat.public_id, "cleared" => "cleared"))
    end

    def funding_state
      [ @cat.month_category_for(@month).reload.attributes, @plan.money_movements.order(:id).map(&:attributes),
        @plan.transactions.order(:id).map(&:attributes), @account.reload.balance ]
    end

    def target_fields = { cadence: "custom", custom_mode: "fill_up", custom_date: DUE.iso8601, amount: "200" }
    def target_path = target_users_budget_category_path(@plan.public_id, @cat.public_id)
    def update_path = target_update_users_budget_category_path(@plan.public_id, @cat.public_id)
end
