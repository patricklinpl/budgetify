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

  test "a new category joins its group at the top, and validation writes nothing" do
    group = @plan.category_groups.not_deleted.where(internal: false).first
    assert_difference -> { group.categories.count }, 1 do
      post "#{@base}/category_groups/#{group.public_id}/categories", params: { category: { name: "AUD Cat A" } }
    end
    assert_equal "AUD Cat A", group.categories.order(:id).last.name

    # The reference places the second Add Category above the first
    # (add_category/create_cat_b.json, captured 2026-12-14) [reference].
    existing = group.categories.not_deleted.order(:position, :id).map(&:name)
    assert_difference -> { group.categories.count }, 1 do
      post "#{@base}/category_groups/#{group.public_id}/categories", params: { category: { name: "AUD Cat B" } }
    end
    grid = PlanGrid.build(@plan).first.find { |entry| entry[:group] == group }
    assert_equal [ "AUD Cat B", *existing ], grid[:rows].map { |row| row[:category].name }

    assert_no_difference -> { group.categories.count } do
      post "#{@base}/category_groups/#{group.public_id}/categories", params: { category: { name: "" } }
    end
    assert_equal "The category name is required.", flash[:category_error]

    assert_no_difference -> { group.categories.count } do
      post "#{@base}/category_groups/#{group.public_id}/categories", params: { category: { name: "AUD Cat A" } }
    end
    assert_equal "A category with this name already exists in this group", flash[:category_error]
  end

  test "a hostile or foreign add_category reopen is ignored and writes nothing" do
    foreign = PlanLifecycle.create_plan(@user, name: "Other plan").category_groups.not_deleted.first
    counts = -> { [ Category.count, CategoryGroup.count ] }
    before = counts.call
    get @base, params: { add_category: '\"><script>alert(1)</script>' }
    assert_response :success
    assert_no_match "data-dialog-open-on-load", response.body
    assert_equal before, counts.call

    get @base, params: { add_category: foreign.public_id }
    assert_response :success
    assert_no_match "data-dialog-open-on-load", response.body
    assert_equal before, counts.call

    get @base, params: { add_group: "2" }
    assert_response :success
    assert_no_match "data-dialog-open-on-load", response.body
    assert_equal before, counts.call

    own = @plan.category_groups.not_deleted.where(internal: false).first
    get @base, params: { add_category: own.public_id }
    assert_response :success
    assert_includes response.body, "data-dialog-open-on-load=\"dlg-add-category-#{own.public_id}\""
  end

  test "the system-managed group gets no dialog markup and no reopen state" do
    Account.open!(budget: @plan, attributes: { "name" => "Visa", "type" => "creditCard", "balance" => 0 })
    managed = @plan.category_groups.not_deleted.find_by!(name: Budget::CREDIT_CARD_PAYMENTS_GROUP_NAME)
    ordinary = @plan.category_groups.not_deleted.where(internal: false).where.not(id: managed.id).first

    get @base, params: { add_category: managed.public_id }
    assert_response :success
    assert_no_match "data-dialog-open-on-load", response.body
    assert_no_match "dlg-add-category-#{managed.public_id}", response.body
    assert_includes response.body, "dlg-add-category-#{ordinary.public_id}"
  end

  test "the system-managed Credit Card Payments group refuses manual creation" do
    Account.open!(budget: @plan, attributes: { "name" => "Visa", "type" => "creditCard", "balance" => 0 })
    group = @plan.category_groups.not_deleted.find_by!(name: Budget::CREDIT_CARD_PAYMENTS_GROUP_NAME)
    assert_no_difference -> { Category.count } do
      post "#{@base}/category_groups/#{group.public_id}/categories", params: { category: { name: "Stowaway" } }
    end
    assert_response :not_found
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
