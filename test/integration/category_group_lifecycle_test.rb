require "test_helper"

class CategoryGroupLifecycleTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = PlanLifecycle.create_plan(@user, name: "Group lifecycle audit")
    @group = @plan.category_groups.create!(name: "AUD Group")
  end

  test "invalid rename and visibility do not save a partial group update" do
    [ "", "bills" ].each do |name|
      before = @group.attributes
      patch group_path, params: { category_group: { name: name, hidden: "true" } }
      assert_response :unprocessable_entity
      assert_includes response.body, name.empty? ? "The group name is required." : "This group name already exists"
      assert_equal before, @group.reload.attributes
    end

    patch group_path, params: { category_group: { name: "AUD Renamed", hidden: "maybe" } }
    assert_response :unprocessable_entity
    assert_equal "AUD Group", @group.reload.name
    assert_not @group.hidden?
  end

  test "a populated group cannot be deleted through the empty-group action" do
    category = @group.categories.create!(budget: @plan, name: "AUD Cat A")
    delete group_path, params: { return_assigned: "1" }
    assert_response :unprocessable_entity
    assert_not @group.reload.deleted?
    assert_not category.reload.deleted?
  end

  test "foreign and system-managed groups are not editable or deletable" do
    other = PlanLifecycle.create_plan(@user, name: "Other plan").category_groups.not_deleted.first
    Account.open!(budget: @plan, attributes: { "name" => "Visa", "type" => "creditCard", "balance" => 0 })
    managed = @plan.category_groups.find_by!(name: Budget::CREDIT_CARD_PAYMENTS_GROUP_NAME)
    [ other, managed ].each do |group|
      before = group.attributes
      get edit_users_budget_category_group_path(@plan.public_id, group.public_id)
      assert_response :not_found
      patch users_budget_category_group_path(@plan.public_id, group.public_id), params: { category_group: { name: "Changed", hidden: "true" } }
      assert_response :not_found
      delete users_budget_category_group_path(@plan.public_id, group.public_id)
      assert_response :not_found
      assert_equal before, group.reload.attributes
    end
    get users_budget_path(@plan.public_id)
    assert_select "a[aria-label='Edit group Credit Card Payments']", count: 0
  end

  private
    def group_path
      users_budget_category_group_path(@plan.public_id, @group.public_id)
    end
end
