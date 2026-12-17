require "test_helper"

# Reordering and moving through the web, the lists that follow the plan order,
# and the API after a move (#411). Synthetic data.
class PlanOrderRequestsTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = @user.budgets.create!(name: "Order web")
    @account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 500_000 })
    @needs = group("Needs", "Groceries", "Transport")
    @wants = group("Wants", "Dining", "Vacation")
    @token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
  end

  def group(name, *categories)
    @plan.category_groups.create!(name: name).tap { |g| categories.each { |c| g.categories.create!(budget: @plan, name: c) } }
  end

  def cat(name) = @plan.categories.not_deleted.find_by!(name: name)
  def names(group) = Category.not_deleted.where(category_group_id: group.id).in_plan_order.pluck(:name)
  def place(category, **params) = patch(users_budget_place_category_path(@plan.public_id, category.public_id), params: params)

  test "the plan shows a Move button on every group and category, and none while a filter or a saved view is active" do
    get users_budget_path(@plan.public_id)
    assert_select "button[aria-label='Move Groceries'][data-move-kind=category]"
    assert_select "button[aria-label='Move Needs'][data-move-kind=group]"
    assert_select "[data-plan-order-target=status][aria-live=polite]"
    get users_budget_path(@plan.public_id, filter: "overspent")
    assert_select "button[data-move-kind]", false
    view = @plan.saved_views.create!(name: "Fun")
    view.saved_view_categories.create!(category: cat("Dining"))
    get users_budget_path(@plan.public_id, view: view.public_id)
    assert_select "button[data-move-kind]", false
  end

  test "a move to another group is saved, announced, and one Undo step; Undo and Redo work from the page" do
    place cat("Vacation"), group: @needs.public_id, before: cat("Transport").public_id
    assert_redirected_to users_budget_path(@plan.public_id)
    assert_equal "Moved Vacation to Needs.", flash[:notice]
    assert_equal [ "Groceries", "Vacation", "Transport" ], names(@needs)
    follow_redirect!
    assert_select "tr.data-table__row[data-group='#{@needs.public_id}'] .budget-grid__label", text: "Vacation"
    assert_select "[data-plan-order-focus-value='category-#{cat("Vacation").public_id}']"
    assert_select "form[action$='/undo']"

    post users_budget_undo_path(@plan.public_id)
    assert_equal [ "Dining", "Vacation" ], names(@wants)
    post users_budget_redo_path(@plan.public_id)
    assert_equal [ "Groceries", "Vacation", "Transport" ], names(@needs)
  end

  test "a reorder records no Undo step" do
    place cat("Groceries"), before: ""
    assert_equal [ "Transport", "Groceries" ], names(@needs)
    assert_equal 0, UndoStep.where(budget_id: @plan.id).count
    patch users_budget_place_category_group_path(@plan.public_id, @wants.public_id), params: { before: @needs.public_id }
    assert_equal [ "Wants", "Needs" ], @plan.category_groups.not_deleted.where(internal: false).in_plan_order.pluck(:name)
    assert_equal "Moved the Wants group.", flash[:notice]
  end

  test "a refusal shows the reason, changes nothing and keeps the stored order" do
    @needs.categories.create!(budget: @plan, name: "vacation")
    before = Category.order(:id).pluck(:id, :category_group_id, :position, :knowledge)
    place cat("Vacation"), group: @needs.public_id
    assert_redirected_to users_budget_path(@plan.public_id)
    assert_equal PlanOrder::NAME_TAKEN, flash[:alert]
    assert_equal before, Category.order(:id).pluck(:id, :category_group_id, :position, :knowledge)
    follow_redirect!
    assert_select "[role=alert]", text: PlanOrder::NAME_TAKEN

    cards = Account.open!(budget: @plan, attributes: { "name" => "Visa", "type" => "creditCard", "balance" => 0 })
    payment = @plan.categories.find_by!(payment_account_id: cards.id)
    place payment, group: @needs.public_id
    assert_match(/stays in its own group/, flash[:alert])
    place cat("Dining"), group: @plan.category_groups.find_by!(name: Budget::CREDIT_CARD_PAYMENTS_GROUP_NAME).public_id
    assert_match(/cannot be moved into/, flash[:alert])
  end

  test "a row deleted in another tab is refused with the reason, also from the edit pages, never a 404 (#411)" do
    dining = cat("Dining")
    dining.update!(deleted: true)
    place dining, group: @needs.public_id
    assert_redirected_to users_budget_path(@plan.public_id)
    assert_equal PlanOrder::GONE, flash[:alert]
    patch users_budget_place_category_path(@plan.public_id, dining.public_id), params: { group: @needs.public_id, after: "top:#{@needs.public_id}", from: "edit" }
    assert_redirected_to users_budget_path(@plan.public_id)
    assert_equal PlanOrder::GONE, flash[:alert]

    @needs.update!(deleted: true)
    patch users_budget_place_category_group_path(@plan.public_id, @needs.public_id), params: { before: "", from: "edit" }
    assert_redirected_to users_budget_path(@plan.public_id)
    assert_equal PlanOrder::GONE, flash[:alert]
    place cat("Vacation"), before: cat("Groceries").public_id
    assert_predicate flash[:alert], :present?
  end

  test "a crafted before parameter is not found, not a 500" do
    patch users_budget_place_category_path(@plan.public_id, cat("Dining").public_id), params: { before: { a: "1" } }
    assert_response :not_found
    patch users_budget_place_category_group_path(@plan.public_id, @wants.public_id), params: { before: { a: "1" } }
    assert_response :not_found
  end

  test "another user's ids are not found and nothing changes" do
    other = users(:two).budgets.create!(name: "Other web")
    foreign_group = other.category_groups.create!(name: "Foreign")
    foreign = foreign_group.categories.create!(budget: other, name: "Foreign cat")
    before = Category.order(:id).pluck(:id, :category_group_id, :position, :knowledge)
    patch users_budget_place_category_path(other.public_id, foreign.public_id), params: { before: "" }
    assert_response :not_found
    patch users_budget_place_category_path(@plan.public_id, foreign.public_id), params: { before: "" }
    assert_response :not_found
    place cat("Dining"), group: foreign_group.public_id
    assert_response :not_found
    place cat("Dining"), before: foreign.public_id
    assert_response :not_found
    patch users_budget_place_category_group_path(@plan.public_id, foreign_group.public_id), params: { before: "" }
    assert_response :not_found
    assert_equal before, Category.order(:id).pluck(:id, :category_group_id, :position, :knowledge)
  end

  test "the edit pages move without JavaScript: Group and Place after" do
    get edit_users_budget_category_path(@plan.public_id, cat("Vacation").public_id)
    assert_select "select#category_place_group option", count: 2
    assert_select "select#category_place_after optgroup[label=Needs] option[value='top:#{@needs.public_id}']"
    patch users_budget_place_category_path(@plan.public_id, cat("Vacation").public_id), params: { from: "edit", group: @needs.public_id, after: cat("Groceries").public_id }
    assert_equal [ "Groceries", "Vacation", "Transport" ], names(@needs)
    patch users_budget_place_category_path(@plan.public_id, cat("Vacation").public_id), params: { from: "edit", group: @wants.public_id, after: "top:#{@wants.public_id}" }
    assert_equal [ "Vacation", "Dining" ], names(@wants)
    patch users_budget_place_category_path(@plan.public_id, cat("Vacation").public_id), params: { from: "edit", group: @needs.public_id, after: cat("Dining").public_id }
    assert_redirected_to edit_users_budget_category_path(@plan.public_id, cat("Vacation").public_id)
    assert_match(/Choose a place in Needs/, flash[:alert])
    assert_equal [ "Vacation", "Dining" ], names(@wants)

    get edit_users_budget_category_group_path(@plan.public_id, @wants.public_id)
    assert_select "select#category_group_place_after option", text: "At the top of the plan"
    patch users_budget_place_category_group_path(@plan.public_id, @wants.public_id), params: { from: "edit", after: "top" }
    assert_equal "Wants", @plan.category_groups.not_deleted.where(internal: false).in_plan_order.first.name
  end

  test "pickers, the Reflect filter, the replacement list and the export follow the plan order" do
    PlanOrder.move_group!(@wants, before: @needs)
    PlanOrder.move_category!(cat("Transport"), group: @needs, before: cat("Groceries"))
    get new_users_budget_account_path(@plan.public_id)
    optgroups = css_select("select#account_pair_category optgroup").map { |g| [ g["label"], g.css("option").map(&:text) ] }
    assert_equal [ [ "Wants", [ "Dining", "Vacation" ] ], [ "Needs", [ "Transport", "Groceries" ] ] ], optgroups
    assert_equal [ "Wants", "Needs" ], css_select("select#account_pair_group option").map(&:text).drop(1)

    get new_users_budget_account_transaction_path(@plan.public_id, @account.public_id)
    assert_equal [ "Dining", "Vacation", "Transport", "Groceries" ], css_select("select#transaction_category_id option").map(&:text).reject { |t| t.blank? || t.start_with?("Inflow") || t == "No category" }

    get new_users_budget_account_scheduled_transaction_path(@plan.public_id, @account.public_id)
    assert_equal [ "Dining", "Vacation", "Transport", "Groceries" ], css_select("select[name='scheduled_transaction[category_id]'] option").map(&:text).reject { |t| t.blank? || t.start_with?("Inflow") || t == "No category" }

    get users_budget_reflect_path(@plan.public_id)
    assert_equal [ "Wants: Dining", "Wants: Vacation", "Needs: Transport", "Needs: Groceries" ], css_select("select#reflect_categories option").map(&:text)

    rows = PlanExport.new(@plan).plan_csv.split("\r\n").drop(1).map { |line| line.split(",")[2..3].join("/").delete('"') }.uniq
    assert_equal [ "Wants/Dining", "Wants/Vacation", "Needs/Transport", "Needs/Groceries" ], rows
    assert_equal [ "Dining", "Vacation", "Transport", "Groceries" ], CategoryRemoval.replacements(@plan, []).map(&:name)
  end

  test "a delta request after a move returns the moved category with its new group id" do
    knowledge = @plan.reload.server_knowledge
    place cat("Vacation"), group: @needs.public_id
    get "/v1/plans/#{@plan.public_id}/categories", headers: { "Authorization" => "Bearer #{@token}" }, params: { last_knowledge_of_server: knowledge }
    assert_response :ok
    moved = response.parsed_body.fetch("data").fetch("category_groups").flat_map { |g| g.fetch("categories") }.find { |c| c["name"] == "Vacation" }
    assert_equal @needs.public_id, moved.fetch("category_group_id")
    assert_operator response.parsed_body.fetch("data").fetch("server_knowledge"), :>, knowledge
  end
end
