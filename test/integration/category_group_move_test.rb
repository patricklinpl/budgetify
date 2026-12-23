require "test_helper"

class CategoryGroupMoveTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Category move")
    @wants = @plan.category_groups.find_by!(name: "Wants")
    @needs = @plan.category_groups.find_by!(name: "Needs")
    @bills = @plan.category_groups.find_by!(name: "Bills")
    @vacation = @wants.categories.find_by!(name: "Vacation")
  end

  test "v1 sees the same category under the new group and then its old group after Undo" do
    token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    headers = { "Authorization" => "Bearer #{token}" }
    origin_cursor = @plan.server_knowledge
    original_position = @vacation.position
    original_rows = @wants.categories.not_deleted.order(:position, :id).ids
    destination_rows = @needs.categories.not_deleted.order(:position, :id).ids
    before = @vacation.attributes.except("category_group_id", "position", "knowledge", "updated_at")
    patch move_path, params: { source_group: @wants.public_id, destination: @needs.public_id }
    assert_response :see_other
    assert_equal destination_rows + [ @vacation.id ], @needs.categories.not_deleted.order(:position, :id).ids
    assert_equal before, @vacation.reload.attributes.except("category_group_id", "position", "knowledge", "updated_at")
    moved_cursor = assert_membership_delta(headers, origin_cursor, @needs)

    post users_budget_undo_path(@plan.public_id)
    assert_response :redirect
    assert_equal [ @wants.id, original_position ], @vacation.reload.values_at(:category_group_id, :position)
    assert_equal original_rows, @wants.categories.not_deleted.order(:position, :id).ids
    assert_membership_delta(headers, moved_cursor, @wants)
  end

  test "invalid destinations, stale origin and protected rows leave records, cursor and earlier Undo alone" do
    patch move_path, params: { source_group: @wants.public_id, destination: @needs.public_id }
    assert_response :see_other
    earlier_step = UndoStep.where(budget: @plan).sole
    follow_redirect!
    hidden = @plan.category_groups.create!(name: "Hidden", hidden: true)
    deleted = @plan.category_groups.create!(name: "Deleted", deleted: true)
    internal = @plan.category_groups.find_by!(internal: true)
    Account.open!(budget: @plan, attributes: { "name" => "Visa", "type" => "creditCard", "balance" => 0 })
    card = @plan.category_groups.find_by!(name: Budget::CREDIT_CARD_PAYMENTS_GROUP_NAME)
    foreign = PlanLifecycle.create_plan(@user, name: "Other plan").category_groups.find_by!(name: "Needs")
    duplicate = @bills.categories.create!(budget: @plan, name: "  vacation  ", hidden: true)
    baseline = snapshot
    [ @needs, hidden, deleted, internal, card, foreign, @bills ].each do |group|
      patch move_path, params: { source_group: @needs.public_id, destination: group.public_id }
      assert_response :see_other
      follow_redirect!
      assert_select "[role=alert]", text: group == @bills ? /category with this name/ : PlanCategoryMove::STALE
      assert_equal baseline, snapshot
    end
    patch move_path, params: { source_group: @wants.public_id, destination: @bills.public_id }
    assert_response :see_other
    assert_equal baseline, snapshot
    assert_equal earlier_step.id, UndoStep.where(budget: @plan).sole.id
    assert duplicate.reload.hidden?

    payment = card.categories.not_deleted.first
    patch users_budget_category_group_move_path(@plan.public_id, payment.public_id),
      params: { source_group: card.public_id, destination: @needs.public_id }
    assert_response :see_other
    assert_equal baseline, snapshot
  end

  test "Undo refuses when relevant sibling order changed and does not affect the stack" do
    patch move_path, params: { source_group: @wants.public_id, destination: @needs.public_id }
    assert_response :see_other
    transportation = @needs.categories.find_by!(name: "Transportation")
    assert PlanOrder.move(@plan, kind: "category", source: transportation.public_id, direction: "up", before: nil)
    stale = snapshot
    post users_budget_undo_path(@plan.public_id)
    assert_response :redirect
    assert_equal stale, snapshot
    assert_not UndoStep.where(budget: @plan).sole.undone?
    assert_equal @needs.id, @vacation.reload.category_group_id
  end

  test "the destination form cannot disclose choices for a plan outside this account" do
    get new_users_budget_category_group_move_path(@plan.public_id, @vacation.public_id)
    assert_response :ok

    foreign = PlanLifecycle.create_plan(users(:two), name: "Different user's plan")
    row = foreign.categories.find_by!(name: "Vacation")
    get new_users_budget_category_group_move_path(foreign.public_id, row.public_id)
    assert_response :not_found
    patch users_budget_category_group_move_path(foreign.public_id, row.public_id),
      params: { source_group: row.category_group.public_id, destination: @needs.public_id }
    assert_response :not_found
    assert_equal "Wants", row.reload.category_group.name
  end

  test "an invalid placement leaves order and history untouched" do
    baseline = snapshot
    patch move_path, params: { source_group: @wants.public_id, destination: @needs.public_id, placement: "middle" }
    assert_response :see_other
    follow_redirect!
    assert_select "[role=alert]", text: PlanCategoryMove::STALE
    assert_equal baseline, snapshot
  end

  private
    def move_path = users_budget_category_group_move_path(@plan.public_id, @vacation.public_id)

    def snapshot
      [ @plan.reload.server_knowledge, @plan.categories.order(:id).map(&:attributes),
        @plan.category_groups.order(:id).map(&:attributes), UndoStep.where(budget: @plan).order(:id).map(&:attributes) ]
    end

    def assert_membership_delta(headers, since, group)
      get "/v1/plans/#{@plan.public_id}/categories", headers: headers, params: { last_knowledge_of_server: since }
      assert_response :ok
      data = response.parsed_body.fetch("data")
      assert_operator data.fetch("server_knowledge"), :>, since
      changes = data.fetch("category_groups")
      assert_equal [ group.public_id ], changes.map { |entry| entry.fetch("id") }
      categories = changes.sole.fetch("categories")
      assert_equal [ @vacation.public_id ], categories.map { |entry| entry.fetch("id") }
      assert_equal group.public_id, categories.sole.fetch("category_group_id")
      assert_equal group.name, categories.sole.fetch("category_group_name")
      data.fetch("server_knowledge")
    end
end
