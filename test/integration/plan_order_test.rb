require "test_helper"

class PlanOrderTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = PlanLifecycle.create_plan(@user, name: "Order test")
    @bills, @needs, @wants = %w[Bills Needs Wants].map { |name| @plan.category_groups.find_by!(name: name) }
    @groceries = @needs.categories.find_by!(name: "Groceries")
    @transport = @needs.categories.find_by!(name: "Transportation")
    @health = @needs.categories.find_by!(name: "Health & Personal Care")
    Account.open!(budget: @plan, attributes: { "name" => "Visa", "type" => "creditCard", "balance" => 0 })
    @protected = @plan.category_groups.find_by!(name: Budget::CREDIT_CARD_PAYMENTS_GROUP_NAME)
    @card = @protected.categories.not_deleted.first
  end

  test "category and group reorders persist; hidden rows and fixed group retain their original slots" do
    hidden = @needs.categories.create!(budget: @plan, name: "Hidden note", hidden: true, position: @transport.position)
    hidden_attributes = hidden.attributes
    hidden_index = ordered(@needs.categories).index(hidden.id)
    managed_index = ordered(@plan.category_groups.not_deleted.where(internal: false)).index(@protected.id)
    patch order_path, params: { kind: "category", source: @groceries.public_id, before: @health.public_id }
    assert_response :see_other
    follow_redirect!
    assert_select "[role=status]", text: "Plan order saved."
    assert_equal [ @transport.id, @groceries.id, @health.id ], ordered(@needs.categories.where(hidden: false)).take(3)
    assert_equal hidden_index, ordered(@needs.categories).index(hidden.id)
    assert_equal hidden_attributes, hidden.reload.attributes

    patch order_path, params: { kind: "group", source: @wants.public_id, before: @bills.public_id }
    assert_response :see_other
    assert_equal [ @wants.id, @bills.id, @needs.id ], ordered(@plan.category_groups.not_deleted.where(id: [ @bills.id, @needs.id, @wants.id ]))
    assert_equal managed_index, ordered(@plan.category_groups.not_deleted.where(internal: false)).index(@protected.id)
  end

  test "invalid and stale moves leave all positions and records untouched" do
    hidden_group = @plan.category_groups.create!(name: "Hidden group", hidden: true)
    hidden = @needs.categories.create!(budget: @plan, name: "Hidden category", hidden: true)
    deleted = @needs.categories.create!(budget: @plan, name: "Deleted category", deleted: true)
    other = PlanLifecycle.create_plan(@user, name: "Another plan")
    another_category = other.categories.not_deleted.where(internal: false).first
    another_group = other.category_groups.not_deleted.where(internal: false).first
    baseline = all_positions
    invalid = [
      { kind: "category", source: @groceries.public_id, before: @bills.categories.first.public_id },
      { kind: "category", source: @groceries.public_id, before: another_category.public_id },
      { kind: "category", source: @groceries.public_id, before: hidden.public_id },
      { kind: "category", source: deleted.public_id, direction: "up" },
      { kind: "category", source: @card.public_id, direction: "up" },
      { kind: "category", source: @groceries.public_id, before: @groceries.public_id },
      { kind: "category", source: @groceries.public_id, direction: "up" },
      { kind: "group", source: @wants.public_id, before: @protected.public_id },
      { kind: "group", source: @protected.public_id, direction: "up" },
      { kind: "group", source: hidden_group.public_id, direction: "up" },
      { kind: "group", source: @wants.public_id, before: another_group.public_id },
      { kind: "group", source: @wants.public_id, before: @bills.public_id, direction: "up" },
      { kind: "group", source: [ @wants.public_id ], direction: "up" }
    ]
    invalid.each do |request|
      patch order_path, params: request
      assert_response :see_other
      assert_equal baseline, all_positions, request.inspect
    end
    follow_redirect!
    assert_select "[role=alert]", text: "The plan order did not change."
    get users_budget_path(@plan.public_id, hidden: 1)
    assert_select "form.plan-order", count: 0
    get users_budget_path(@plan.public_id, filter: "overspent")
    assert_select "form.plan-order", count: 0
  end

  test "a plan outside the current user's account isn't writable" do
    foreign = PlanLifecycle.create_plan(users(:two), name: "Different user's plan")
    baseline = all_positions
    patch users_budget_plan_order_path(foreign.public_id), params: { kind: "group", source: foreign.category_groups.last.public_id, direction: "up" }
    assert_response :not_found
    assert_equal baseline, all_positions
  end

  test "position-only changes leave the v1 category payload and sync cursors unchanged" do
    token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    headers = { "Authorization" => "Bearer #{token}" }
    categories = "/v1/plans/#{@plan.public_id}/categories"
    get categories, headers: headers
    assert_response :ok
    initial_categories = response.parsed_body.fetch("data")
    get "/v1/plans", headers: headers
    assert_response :ok
    initial_plans = response.parsed_body.fetch("data")

    patch order_path, params: { kind: "category", source: @groceries.public_id, direction: "down" }
    assert_response :see_other
    patch order_path, params: { kind: "group", source: @wants.public_id, before: @bills.public_id }
    assert_response :see_other
    assert_equal @transport.id, ordered(@needs.categories).first
    assert_equal @wants.id, ordered(@plan.category_groups.where(id: [ @bills.id, @needs.id, @wants.id ])).first

    get categories, headers: headers
    assert_response :ok
    assert_equal initial_categories, response.parsed_body.fetch("data")
    get categories, params: { last_knowledge_of_server: initial_categories.fetch("server_knowledge") }, headers: headers
    assert_response :ok
    assert_equal({ "category_groups" => [], "server_knowledge" => initial_categories.fetch("server_knowledge") }, response.parsed_body.fetch("data"))
    get "/v1/plans", params: { last_knowledge_of_server: initial_plans.fetch("server_knowledge") }, headers: headers
    assert_response :ok
    assert_equal({ "plans" => [], "default_plan" => nil, "server_knowledge" => initial_plans.fetch("server_knowledge") }, response.parsed_body.fetch("data"))
  end

  test "saved views and loan pickers follow repeated plan moves without changing selections" do
    loan = Account.open!(budget: @plan, attributes: { "name" => "Car", "type" => "autoLoan", "balance" => -9_750_000 })
    loan.update!(paired_category: @groceries)
    view = @plan.saved_views.create!(name: "Food", categories: [ @groceries ])
    hidden = @needs.categories.create!(budget: @plan, name: "Reserve", hidden: true)
    @needs.categories.create!(budget: @plan, name: "Retired", deleted: true)

    [ [ @wants, @bills, @groceries, @health ], [ @needs, @wants, @health, @transport ] ].each do |group, before_group, category, before_category|
      patch order_path, params: { kind: "group", source: group.public_id, before: before_group.public_id }
      assert_response :see_other
      patch order_path, params: { kind: "category", source: category.public_id, before: before_category.public_id }
      assert_response :see_other

      groups = @plan.category_groups.not_deleted.where(internal: false).order(:position, :id)
      categories = groups.flat_map { |g| g.categories.not_deleted.where(internal: false).order(:position, :id) }
      get users_budget_path(@plan.public_id)
      %w[dlg-new-view dlg-manage-views].each do |dialog|
        options = css_select("##{dialog} .budget-views__option input")
        assert_equal categories.map(&:public_id), options.map { |input| input["value"] }
        assert_select "##{dialog} label", text: "#{hidden.name} (hidden)"
      end
      assert_select "#dlg-manage-views .budget-views__option input[checked][value='#{@groceries.public_id}']"

      eligible = categories.reject(&:payment_account_id)
      get new_users_budget_account_path(@plan.public_id)
      assert_equal groups.map(&:name), css_select("#account_pair_category optgroup").map { |node| node["label"] }
      assert_equal groups.map(&:public_id), css_select("#account_pair_group option").drop(1).map { |node| node["value"] }
      assert_equal eligible.map(&:public_id), css_select("#account_pair_category option").drop(1).map { |node| node["value"] }

      get edit_users_budget_account_path(@plan.public_id, loan.public_id)
      assert_equal eligible.map(&:public_id), css_select("#account_pair_category option").drop(1).map { |node| node["value"] }
      assert_select "#account_pair_category option[selected][value='#{@groceries.public_id}']", text: "Groceries"
      assert_equal @groceries.id, loan.reload.paired_category_id
      assert_equal(-9_750_000, loan.balance)
      assert_equal [ @groceries.id ], view.reload.category_ids
    end
  end

  private
    def order_path = users_budget_plan_order_path(@plan.public_id)
    def ordered(scope) = scope.order(:position, :id).ids
    def all_positions = [ CategoryGroup.order(:id).pluck(:id, :position), Category.order(:id).pluck(:id, :category_group_id, :position) ]
end
