require "test_helper"

# Sidebar plan menu and View All Plans (#54 PLAN-01 switching, PLAN-CANCEL-01,
# PLAN-06, PLAN-ID-02). The browser behavior is in test/system/plan_menu_test.rb.
class PlanMenuTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    sign_in_as(@user)
    @plan_a = PlanLifecycle.create_plan(@user, name: "TEST Plan A")
    @plan_b = PlanLifecycle.create_plan(@user, name: "TEST Plan B")
    @foreign = users(:two).budgets.create!(name: "Not mine")
  end

  test "the plan name opens a plan menu with settings, export, the owner's plans, View All Plans and Create New Plan" do
    get users_budget_path(@plan_a.public_id)

    assert_response :success
    assert_select "nav[aria-label='Plan navigation'] button#plan-menu-trigger[aria-haspopup=menu][aria-expanded=false][aria-controls=plan-menu]" do
      assert_select ".app-shell-plan-name", "TEST Plan A"
    end
    assert_select "ul#plan-menu[role=menu][aria-labelledby=plan-menu-trigger][hidden]" do
      assert_select "a[role=menuitem][href='#{settings_users_budget_path(@plan_a.public_id)}']", "Plan Settings"
      assert_select "a[role=menuitem][href='#{users_budget_export_path(@plan_a.public_id)}']", "Export Plan"
      assert_select "a[role=menuitem][href='#{users_budgets_path}']", "View All Plans"
      assert_select "a[role=menuitem][href=?]", users_budgets_path(new: 1, from_plan: @plan_a.public_id, anchor: "new-plan"), "Create New Plan"
      assert_select "[role=group][aria-labelledby=plan-menu-open-label] a[role=menuitem]", count: 2
      assert_select "a[role=menuitem][href='#{users_budget_path(@plan_a.public_id)}'][aria-current=true]", /TEST Plan A\s*Current/
      assert_select "a[role=menuitem][href='#{users_budget_path(@plan_b.public_id)}']:not([aria-current])", "TEST Plan B"
    end
    assert_no_match "Not mine", response.body
    assert_no_match @foreign.public_id, response.body
  end

  test "the plan menu is on every shell page, with the current plan marked" do
    [ settings_users_budget_path(@plan_b.public_id), users_budget_reflect_path(@plan_b.public_id),
      users_budget_export_path(@plan_b.public_id) ].each do |path|
      get path
      assert_response :success
      assert_select "#plan-menu a[aria-current=true]", { count: 1, text: /TEST Plan B/ }, path
    end
  end

  test "a long plan list keeps the current plan and points at View All Plans for the rest" do
    10.times { |i| @user.budgets.create!(name: "AAA Plan #{i}") }
    zulu = @user.budgets.create!(name: "ZZZ Current")

    get users_budget_path(zulu.public_id)

    links = css_select("#plan-menu [role=group] a[role=menuitem]")
    assert_equal AppShellHelper::PLAN_MENU_LIMIT, links.size
    assert_equal "ZZZ Current", links.last.at_css(".app-shell-plan-menu__plan-name").text
    assert_equal "true", links.last["aria-current"]
    # 13 plans in all, 8 shown.
    assert_select "#plan-menu .menu__note", "5 more plans in View All Plans"
  end

  test "switching plans shows each plan's own accounts and figures" do
    Account.open!(budget: @plan_a, attributes: { "name" => "Cash", "type" => "cash", "balance" => -278_210 })
    Account.open!(budget: @plan_a, attributes: { "name" => "Savings", "type" => "savings", "balance" => 45_000 })
    Account.open!(budget: @plan_b, attributes: { "name" => "Cash", "type" => "cash", "balance" => 935_000 })
    Account.open!(budget: @plan_b, attributes: { "name" => "Card A", "type" => "creditCard", "balance" => -100_000 })

    get users_budget_path(@plan_a.public_id)
    assert_select ".app-shell-accounts .app-shell-account", 2
    assert_select ".app-shell-account", /Cash\s*-\$278\.21/
    assert_select ".app-shell-account", /Savings\s*\$45\.00/
    assert_select ".app-shell-account", { text: /Card A/, count: 0 }

    get users_budget_path(@plan_b.public_id)
    assert_select ".app-shell-plan-name", "TEST Plan B"
    assert_select ".app-shell-account", /Cash\s*\$935\.00/
    assert_select ".app-shell-account", /Card A\s*-\$100\.00/
    assert_select ".app-shell-account", { text: /Savings/, count: 0 }

    get users_budget_path(@plan_a.public_id)
    assert_select ".app-shell-plan-name", "TEST Plan A"
    assert_select ".app-shell-account", /Cash\s*-\$278\.21/
  end

  test "View All Plans lists every owned plan as a link, the current one included, and no one else's" do
    get users_budgets_path

    assert_response :success
    assert_select "ul.budget-list[aria-label='Your plans'] li a.budget-selection-card", 2
    assert_select "a.budget-selection-card[href='#{users_budget_path(@plan_a.public_id)}'] .budget-selection-name", "TEST Plan A"
    assert_select "a.budget-selection-card[href='#{users_budget_path(@plan_b.public_id)}'] .budget-selection-name", "TEST Plan B"
    assert_no_match "Not mine", response.body
  end

  test "PLAN-06 the New plan form states who can see the plan before it is created" do
    get users_budgets_path

    assert_select "form#new-plan" do
      assert_select "input#new_plan_name[aria-describedby='new_plan_audience']:not([autofocus])"
      assert_select "p#new_plan_audience", "Only you can see this plan. Budgetify does not share plans with anyone, and creating one sends no invitation."
    end
  end

  test "Create New Plan from the menu puts focus in the plan name field" do
    get users_budgets_path(new: 1)

    assert_select "form#new-plan input#new_plan_name[autofocus]"
  end

  test "only an owned originating plan provides a New Plan Cancel link" do
    get users_budgets_path(new: 1, from_plan: @plan_a.public_id)
    assert_response :success
    assert_select "#new-plan a[href=?]", users_budget_path(@plan_a.public_id), "Cancel"
    assert_select "#new-plan input[name=from_plan][value=?]", @plan_a.public_id

    [ {}, { new: 1 }, { new: 1, from_plan: @foreign.public_id }, { new: 1, from_plan: { id: @plan_a.public_id } } ].each do |query|
      get users_budgets_path, params: query
      assert_response :success
      assert_select "#new-plan a", text: "Cancel", count: 0
      assert_select "#new-plan input[name=from_plan]", count: 0
      assert_select "#new-plan button[type=submit]", "Create plan"
    end
  end

  test "a rejected New Plan retains its owned Cancel destination" do
    assert_no_difference -> { Budget.count } do
      post users_budgets_path, params: { from_plan: @plan_a.public_id, budget: { name: "   " } }
    end

    assert_response :unprocessable_entity
    assert_select "#new-plan a[href=?]", users_budget_path(@plan_a.public_id), "Cancel"
    assert_select "#new-plan input[name=from_plan][value=?]", @plan_a.public_id
    assert_select "#new-plan input[aria-invalid=true]"
  end

  test "a rejected new plan keeps the audience statement and points at the error, without autofocus" do
    assert_no_difference -> { Budget.count } do
      post users_budgets_path, params: { budget: { name: "   " } }
    end

    assert_response :unprocessable_entity
    assert_select "input#new_plan_name[aria-invalid=true][aria-describedby='new_plan_audience new_plan_error']:not([autofocus])"
    assert_select "p#new_plan_audience"
  end

  test "another user's plan id is a 404 and shows no plan menu" do
    get users_budget_path(@foreign.public_id)

    assert_response :not_found
  end
end
