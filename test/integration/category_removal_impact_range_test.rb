require "test_helper"

# #593: CategoryRemoval.impact summed month rows in SQL, so totals past the
# signed 64-bit range raised "integer overflow" (a 500) before the range
# check. Totals are now exact Ruby sums; one outside the range is refused
# with AmountRange::CATEGORY_MONTH. Real rows and requests, nothing mocked.
class CategoryRemovalImpactRangeTest < ActionDispatch::IntegrationTest
  MIN = AmountRange::RANGE.begin
  MAX = AmountRange::RANGE.end
  MESSAGE = AmountRange::CATEGORY_MONTH

  setup do
    @user = User.create!(email_address: "impact-range-#{SecureRandom.hex(4)}@example.com", password: "password123")
    @headers = { "Authorization" => "Bearer #{@user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!}" }
    @plan = @user.budgets.create!(name: "Impact range")
    @group = @plan.category_groups.create!(name: "Outgoing")
    @one = @group.categories.create!(budget: @plan, name: "One")
    @two = @group.categories.create!(budget: @plan, name: "Two")
    @month = Date.current.beginning_of_month
    @path = "/v1/plans/#{@plan.public_id}"
  end

  test "impact sums assigned and activity exactly at both boundaries" do
    { "budgeted" => :assigned, "activity" => :activity }.each do |column, key|
      [ [ MAX - 10, 10, MAX ], [ MIN + 10, -10, MIN ] ].each do |first, second, total|
        reset_rows
        @one.month_categories.create!(month: @month, column => first)
        @two.month_categories.create!(month: @month, column => second)
        assert_equal total, CategoryRemoval.impact([ @one, @two ])[key]
      end
    end
  end

  test "impact refuses a total one past either boundary for assigned and for activity" do
    %w[budgeted activity].each do |column|
      [ [ MAX - 10, 11 ], [ MIN + 10, -11 ] ].each do |first, second|
        reset_rows
        @one.month_categories.create!(month: @month, column => first)
        @two.month_categories.create!(month: @month, column => second)
        error = assert_raises(CategoryRemoval::Blocked) { CategoryRemoval.impact([ @one, @two ]) }
        assert_equal MESSAGE, error.message
        exact = CategoryRemoval.impact([ @one, @two ], check: false)
        assert_equal first + second, exact[column == "budgeted" ? :assigned : :activity]
      end
    end
  end

  test "DELETE group answers 422 with nothing written when assigned or activity overflow" do
    %w[budgeted activity].each do |column|
      reset_rows
      @one.month_categories.create!(month: @month, column => MAX - 10)
      @two.month_categories.create!(month: @month, column => 100)
      cursor = @plan.reload.server_knowledge
      delete "#{@path}/category_groups/#{@group.public_id}", headers: @headers
      assert_response :unprocessable_entity
      assert_equal({ "id" => "422", "name" => "unprocessable_entity", "detail" => MESSAGE }, response.parsed_body.fetch("error"))
      assert_unchanged(cursor)
    end
  end

  test "DELETE category answers 422 with nothing written when its months overflow together" do
    %w[budgeted activity].each do |column|
      reset_rows
      @one.month_categories.create!(month: @month, column => MAX - 10)
      @one.month_categories.create!(month: @month.prev_month, column => 100)
      cursor = @plan.reload.server_knowledge
      delete "#{@path}/categories/#{@one.public_id}", headers: @headers
      assert_response :unprocessable_entity
      assert_equal MESSAGE, response.parsed_body.dig("error", "detail")
      assert_unchanged(cursor)
    end
  end

  test "a replacement does not bypass the refusal" do
    keep = @plan.category_groups.create!(name: "Kept").categories.create!(budget: @plan, name: "Keep")
    @one.month_categories.create!(month: @month, budgeted: MAX - 10)
    @two.month_categories.create!(month: @month, budgeted: 100)
    delete "#{@path}/category_groups/#{@group.public_id}", params: { replacement_category_id: keep.public_id }, headers: @headers
    assert_response :unprocessable_entity
    assert_equal MESSAGE, response.parsed_body.dig("error", "detail")
    assert_not @group.reload.deleted?
  end

  test "normal deletions still work and report the exact totals" do
    @one.month_categories.create!(month: @month, budgeted: 500, activity: -200)
    @two.month_categories.create!(month: @month, budgeted: 700, activity: -300)
    delete "#{@path}/category_groups/#{@group.public_id}", headers: @headers
    assert_response :unprocessable_entity
    assert_equal [ 1200, -500 ], response.parsed_body.fetch("impact").values_at("assigned", "activity")
    delete "#{@path}/category_groups/#{@group.public_id}", params: { return_assigned: "true" }, headers: @headers
    assert_response :unprocessable_entity # activity is history, so a replacement is still required
    @one.month_categories.update_all(activity: 0)
    @two.month_categories.update_all(activity: 0)
    delete "#{@path}/category_groups/#{@group.public_id}", params: { return_assigned: "true" }, headers: @headers
    assert_response :ok
    assert @group.reload.deleted?
  end

  test "the web dialogs show the message instead of a 500 and delete nothing" do
    post session_path, params: { email_address: @user.email_address, password: "password123" }
    @one.month_categories.create!(month: @month, budgeted: MAX - 10)
    @two.month_categories.create!(month: @month, budgeted: 100)
    @one.month_categories.create!(month: @month.prev_month, budgeted: 100)

    get edit_users_budget_category_group_path(@plan.public_id, @group.public_id)
    assert_response :success
    assert_select "ul li", text: MESSAGE
    delete users_budget_category_group_path(@plan.public_id, @group.public_id), params: { return_assigned: "1" }
    assert_response :unprocessable_entity
    assert_select "ul li", text: MESSAGE, count: 1
    assert_not @group.reload.deleted?

    get edit_users_budget_category_path(@plan.public_id, @one.public_id)
    assert_response :success
    assert_select "ul li", text: MESSAGE
    delete users_budget_category_path(@plan.public_id, @one.public_id), params: { return_assigned: "1" }
    assert_response :unprocessable_entity
    assert_select "ul li", text: MESSAGE, count: 1
    assert_not @one.reload.deleted?
    assert_equal 3, MonthCategory.where(category_id: [ @one.id, @two.id ]).count
  end

  private
    def reset_rows
      MonthCategory.where(category_id: [ @one.id, @two.id ]).delete_all
    end

    def assert_unchanged(cursor)
      assert_not @group.reload.deleted?
      assert_not @one.reload.deleted?
      assert_equal 0, MoneyMovement.where(budget_id: @plan.id).count
      assert_equal cursor, @plan.reload.server_knowledge
      assert_equal 2, MonthCategory.where(category_id: [ @one.id, @two.id ]).count
    end
end
