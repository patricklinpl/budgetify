require "test_helper"

# #56 CAT-01 (create half) [reference]: group and category creation from the
# plan page, its exact validation messages, top-of-plan group placement and
# plan isolation. Browser behavior is in category_creation_system_test.rb.
class CategoryCreationTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = PlanLifecycle.create_plan(@user, name: "Creation plan")
    @base = "/users/budgets/#{@plan.public_id}"
  end

  teardown { Rails.cache.clear }

  test "a new group lands at the top of the grid order" do
    assert_difference -> { @plan.category_groups.count }, 1 do
      post "#{@base}/category_groups", params: { category_group: { name: "AUD Group" } }
    end
    assert_redirected_to @base
    group = @plan.category_groups.find_by!(name: "AUD Group")
    assert_equal @plan.category_groups.not_deleted.order(:position, :id).first, group
    follow_redirect!
    assert_select "tr.data-table__group" do |rows|
      assert_includes rows.first.text, "AUD Group"
    end
  end

  test "group validation keeps the reference messages and writes nothing" do
    assert_no_difference -> { @plan.category_groups.count } do
      post "#{@base}/category_groups", params: { category_group: { name: "" } }
    end
    assert_redirected_to "#{@base}?add_group=1"
    assert_equal "The group name is required.", flash[:category_group_error]

    existing = @plan.category_groups.not_deleted.first
    assert_no_difference -> { @plan.category_groups.count } do
      post "#{@base}/category_groups", params: { category_group: { name: existing.name } }
    end
    assert_equal "This group name already exists", flash[:category_group_error]
  end

  test "a new category joins its group, and validation writes nothing" do
    group = @plan.category_groups.not_deleted.where(internal: false).first
    assert_difference -> { group.categories.count }, 1 do
      post "#{@base}/category_groups/#{group.public_id}/categories", params: { category: { name: "AUD Cat A" } }
    end
    assert_equal "AUD Cat A", group.categories.order(:id).last.name

    assert_no_difference -> { group.categories.count } do
      post "#{@base}/category_groups/#{group.public_id}/categories", params: { category: { name: "" } }
    end
    assert_equal "The category name is required.", flash[:category_error]

    assert_no_difference -> { group.categories.count } do
      post "#{@base}/category_groups/#{group.public_id}/categories", params: { category: { name: "AUD Cat A" } }
    end
    assert_equal "A category with this name already exists in this group", flash[:category_error]
  end

  test "another plan's group id is a 404 and writes nothing" do
    other = PlanLifecycle.create_plan(@user, name: "Other plan")
    foreign = other.category_groups.not_deleted.where(internal: false).first
    assert_no_difference -> { Category.count } do
      post "#{@base}/category_groups/#{foreign.public_id}/categories", params: { category: { name: "Stowaway" } }
    end
    assert_response :not_found
  end
end
