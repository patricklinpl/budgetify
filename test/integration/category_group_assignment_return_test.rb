require "test_helper"

class CategoryGroupAssignmentReturnTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = PlanLifecycle.create_plan(@user, name: "Assignment return checks")
    @account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 990_000 })
    @group = @plan.category_groups.create!(name: "Return group")
    @category = @group.categories.create!(budget: @plan, name: "Return category")
    @month = Date.current.beginning_of_month
    MonthAssignment.set!(budget: @plan, category: @category, month: @month, amount: 12_000, user: @user)
  end

  test "an active scheduled child blocks a previously issued confirmation without writes" do
    digest = preview_digest
    child = scheduled_child
    assert_equal 1, CategoryRemoval.impact([ @category ])[:scheduled_transactions]
    before = snapshot
    delete group_path, params: { return_assigned: "1", return_digest: digest }
    assert_response :unprocessable_entity
    assert_select "#dlg-return-group-assignment", count: 0
    assert_equal before, snapshot
    assert_not child.reload.deleted?
  end

  test "a tombstoned scheduled child stays untouched and does not block returning the assignment" do
    child = scheduled_child
    child.update!(deleted: true)
    before = child.attributes
    assert_equal 0, CategoryRemoval.impact([ @category ])[:scheduled_transactions]
    assert_difference -> { @plan.money_movements.not_deleted.count }, 1 do
      delete group_path, params: { return_assigned: "1", return_digest: preview_digest }
      assert_redirected_to users_budget_path(@plan.public_id)
    end
    assert_equal before, child.reload.attributes
    assert @group.reload.deleted?
    assert_equal 990_000, MonthSerializer.new(@plan, @month).as_json.fetch(:to_be_budgeted)
  end

  test "unconfirmed and unsupported assignment shapes do not delete a group" do
    digest = preview_digest
    before = snapshot
    [ {}, { return_assigned: "1" }, { return_assigned: "1", return_digest: "wrong" } ].each do |params|
      delete group_path, params: params
      assert_response :unprocessable_entity
      assert_equal before, snapshot
    end
    original = @plan.money_movements.not_deleted.sole
    original.update!(deleted: true)
    assert_no_difference -> { @plan.money_movements.count } do
      delete group_path, params: { return_assigned: "1", return_digest: digest }
      assert_response :unprocessable_entity
    end
    assert_not @group.reload.deleted?
  end

  test "multiple active children, rows outside the month, and targets stay unsupported" do
    other = @group.categories.create!(budget: @plan, name: "Second category")
    get edit_users_budget_category_group_path(@plan.public_id, @group.public_id)
    assert_select "#dlg-return-group-assignment", count: 0
    other.update!(deleted: true)
    MonthCategory.create!(category: @category, month: @month.next_month, budgeted: 1_000)
    get edit_users_budget_category_group_path(@plan.public_id, @group.public_id)
    assert_select "#dlg-return-group-assignment", count: 0
    @category.month_categories.find_by!(month: @month.next_month).destroy!
    MonthlyTarget.set!(@category, 100_000, month: @month)
    get edit_users_budget_category_group_path(@plan.public_id, @group.public_id)
    assert_select "#dlg-return-group-assignment", count: 0
    assert_not @group.reload.deleted?
  end

  private
    def group_path = users_budget_category_group_path(@plan.public_id, @group.public_id)

    def preview_digest
      get edit_users_budget_category_group_path(@plan.public_id, @group.public_id)
      assert_select "#dlg-return-group-assignment input[name=return_digest]", count: 1
      css_select("input[name=return_digest]").first["value"]
    end

    def snapshot
      [ @group.reload.attributes, @category.reload.attributes, @category.month_category_for(@month).attributes,
        @plan.money_movements.order(:id).map(&:attributes), @plan.money_movement_groups.order(:id).map(&:attributes),
        @account.reload.balance, @plan.reload.server_knowledge ]
    end

    def scheduled_child
      date = Date.current.tomorrow
      parent = @plan.scheduled_transactions.create!(account: @account, date_first: date, date_next: date, frequency: "monthly", amount: -5_000)
      parent.scheduled_sub_transactions.create!(category: @category, amount: -5_000)
    end
    end
