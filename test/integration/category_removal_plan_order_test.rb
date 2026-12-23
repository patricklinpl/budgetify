require "test_helper"

# #411 audit: the "Move everything to" pickers in the category and group delete
# dialogs follow the saved plan order, not group name then category name.
class CategoryRemovalPlanOrderTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @user = users(:one)
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Removal order")
    @account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    @alpha = @plan.category_groups.create!(name: "Alpha")
    @beta = @plan.category_groups.create!(name: "Beta")
    @doomed = @plan.category_groups.create!(name: "Zed doomed")
    @a1 = @alpha.categories.create!(budget: @plan, name: "A1")
    @a2 = @alpha.categories.create!(budget: @plan, name: "A2")
    @b1 = @beta.categories.create!(budget: @plan, name: "B1")
    @b2 = @beta.categories.create!(budget: @plan, name: "B2")
    @source = @doomed.categories.create!(budget: @plan, name: "Source")
    @sibling = @doomed.categories.create!(budget: @plan, name: "Sibling")
    # Never offered: hidden, deleted, payment and hidden-group categories.
    card = Account.open!(budget: @plan, attributes: { "name" => "Card", "type" => "creditCard", "balance" => 0 })
    @alpha.categories.create!(budget: @plan, name: "Hidden one", hidden: true)
    @alpha.categories.create!(budget: @plan, name: "Gone one", deleted: true)
    @plan.category_groups.create!(name: "Hid", hidden: true).categories.create!(budget: @plan, name: "In hidden group")
    @excluded_names = [ "Hidden one", "Gone one", "In hidden group", card.payment_category.name, Budget::INFLOW_CATEGORY_NAME ]
    payee = @plan.payees.find_or_create_by!(name: "Shop")
    [ @source, @sibling ].each do |category|
      @plan.transactions.create!(account: @account, payee: payee, category: category, date: Date.current, amount: -1_000,
        cleared: "cleared", approved: true).apply_amounts!(+1)
    end
  end

  teardown { Rails.cache.clear }

  test "both delete dialogs list replacements in saved plan order and keep the selection" do
    # Name order before any move: Alpha first, A1 before A2.
    assert_equal [ "Alpha: A1", "Alpha: A2", "Beta: B1", "Beta: B2" ], category_options.first(4)

    move("group", @beta, "up")
    move("category", @a2, "up")
    assert_equal [ "Beta: B1", "Beta: B2", "Alpha: A2", "Alpha: A1" ], category_options.first(4)
    assert_equal [ "Beta: B1", "Beta: B2", "Alpha: A2", "Alpha: A1", "Zed doomed: Sibling" ], category_options
    assert_equal [ "Beta: B1", "Beta: B2", "Alpha: A2", "Alpha: A1" ], group_options

    # A second saved reorder is picked up.
    move("group", @alpha, "up")
    assert_equal [ "Alpha: A2", "Alpha: A1", "Beta: B1", "Beta: B2", "Zed doomed: Sibling" ], category_options
    assert_equal [ "Alpha: A2", "Alpha: A1", "Beta: B1", "Beta: B2" ], group_options

    # A refused delete (stale digest) re-renders the dialog with the same order and the choice kept.
    delete users_budget_category_path(@plan.public_id, @source.public_id), params: { replacement_id: @b1.public_id, impact_digest: "stale" }
    assert_response :unprocessable_entity
    assert_equal [ @b1.public_id ], css_select("select#removal_replacement_id option[selected]").map { |node| node["value"] }
    assert_equal [ "Alpha: A2", "Alpha: A1", "Beta: B1", "Beta: B2", "Zed doomed: Sibling" ], options(false)
    delete users_budget_category_group_path(@plan.public_id, @doomed.public_id), params: { replacement_id: @a1.public_id, impact_digest: "stale" }
    assert_response :unprocessable_entity
    assert_equal [ @a1.public_id ], css_select("select#removal_replacement_id option[selected]").map { |node| node["value"] }
    assert_equal [ "Alpha: A2", "Alpha: A1", "Beta: B1", "Beta: B2" ], options(false)
  end

  test "excluded categories stay out of both pickers" do
    names = category_options(all: true) + group_options(all: true)
    @excluded_names.each { |name| assert names.none? { |label| label.end_with?(": #{name}") }, name }
    assert_not_includes group_options(all: true), "Zed doomed: Source"
    assert_not_includes category_options(all: true), "Zed doomed: Source"
  end

  private
    def move(kind, record, direction)
      patch users_budget_plan_order_path(@plan.public_id), params: { kind: kind, source: record.public_id, direction: direction }
      assert_response :see_other
    end

    def category_options(all: false)
      get edit_users_budget_category_path(@plan.public_id, @source.public_id)
      assert_response :ok
      options(all)
    end

    def group_options(all: false)
      get edit_users_budget_category_group_path(@plan.public_id, @doomed.public_id)
      assert_response :ok
      options(all)
    end

    # The new plan also seeds default groups; only this test's groups are compared.
    def options(all)
      labels = css_select("select#removal_replacement_id option").reject { |node| node["value"].blank? }.map { |node| node.text.strip }
      all ? labels : labels.grep(/\A(Alpha|Beta|Zed doomed): /)
    end
end
