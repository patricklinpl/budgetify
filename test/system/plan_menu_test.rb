require "application_system_test_case"

# Sidebar plan menu in the browser (#54): switching plans restores each plan's
# own state (PLAN-01, PLAN-ID-02), View All Plans and choosing the current plan
# (PLAN-CANCEL-01), Create New Plan with its audience statement (PLAN-01,
# PLAN-06), keyboard use, and the menu on the phone rail.
class PlanMenuSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan_a = PlanLifecycle.create_plan(@user, name: "TEST Plan A")
    Account.open!(budget: @plan_a, attributes: { "name" => "Cash", "type" => "cash", "balance" => -278_210 })
    Account.open!(budget: @plan_a, attributes: { "name" => "Savings", "type" => "savings", "balance" => 45_000 })
    @plan_b = PlanLifecycle.create_plan(@user, name: "TEST Plan B")
    Account.open!(budget: @plan_b, attributes: { "name" => "Cash", "type" => "cash", "balance" => 935_000 })
    Account.open!(budget: @plan_b, attributes: { "name" => "Card A", "type" => "creditCard", "balance" => -100_000 })
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  def open_plan_menu
    assert_selector "#plan-menu-trigger[aria-expanded=false]"
    settled_click_button_until("plan-menu-trigger", name: "plan menu trigger") { page.has_selector?("#plan-menu:not([hidden])", wait: 0) }
    assert_selector "#plan-menu-trigger[aria-expanded=true]"
  end

  def assert_plan_a
    assert_selector ".app-shell-plan-name", text: "TEST Plan A"
    within(".app-shell-sidebar") do
      assert_selector ".app-shell-account", text: /Cash\s*-\$278\.21/
      assert_selector ".app-shell-account", text: /Savings\s*\$45\.00/
      assert_no_selector ".app-shell-account", text: "Card A"
    end
  end

  def assert_plan_b
    assert_selector ".app-shell-plan-name", text: "TEST Plan B"
    within(".app-shell-sidebar") do
      assert_selector ".app-shell-account", text: /Cash\s*\$935\.00/
      assert_selector ".app-shell-account", text: /Card A\s*-\$100\.00/
      assert_no_selector ".app-shell-account", text: "Savings"
    end
  end

  test "PLAN-01 switching plans from the plan menu restores each plan's own accounts" do
    visit users_budget_path(@plan_a.public_id)
    assert_plan_a

    open_plan_menu
    within("#plan-menu") { settled_click_link "TEST Plan B" }
    assert_current_path users_budget_path(@plan_b.public_id)
    assert_plan_b
    assert_selector "#plan-menu[hidden]", visible: :all

    open_plan_menu
    within("#plan-menu") { settled_click_link "TEST Plan A" }
    assert_current_path users_budget_path(@plan_a.public_id)
    assert_plan_a

    # Back returns to plan B from the Turbo cache with its menu closed.
    page.go_back
    assert_current_path users_budget_path(@plan_b.public_id)
    assert_plan_b
    assert_selector "#plan-menu-trigger[aria-expanded=false]"
    assert_selector "#plan-menu[hidden]", visible: :all
  end

  test "PLAN-ID-02 switching and reloading preserves the active, archived and fresh plan identities and balances" do
    Account.open!(budget: @plan_a, attributes: { "name" => "Card A", "type" => "creditCard", "balance" => 0 })
    Account.open!(budget: @plan_b, attributes: { "name" => "Card B", "type" => "creditCard", "balance" => -100_000 })
    archived_id = @plan_b.public_id
    fresh = PlanLifecycle.fresh_start(@plan_b)
    @plan_b.reload
    assert_equal archived_id, @plan_b.public_id
    assert_match(/\ATEST Plan B \(archived \d{4}-\d{2}-\d{2}\)\z/, @plan_b.name)
    assert_equal "TEST Plan B", fresh.name
    assert_equal 3, [ @plan_a.public_id, archived_id, fresh.public_id ].uniq.length

    visit users_budget_path(@plan_a.public_id)
    states = [
      [ @plan_b, [ /Cash\s*\$935\.00/, /Card A\s*-\$100\.00/, /Card B\s*-\$100\.00/ ], "$935.00", "archived" ],
      [ fresh, [ /Cash\s*\$0\.00/, /Card A\s*\$0\.00/, /Card B\s*\$0\.00/ ], "$0.00", "fresh" ],
      [ @plan_a, [ /Cash\s*-\$278\.21/, /Savings\s*\$45\.00/, /Card A\s*\$0\.00/ ], "-$233.21", "active" ]
    ]
    states.each do |plan, balances, ready_to_assign, label|
      path = users_budget_path(plan.public_id)
      open_plan_menu
      within("#plan-menu") { settled_click_link plan.name, exact: true }
      assert_plan_identity_and_balances(plan, path, balances, ready_to_assign)
      page.refresh
      assert_plan_identity_and_balances(plan, path, balances, ready_to_assign)
      if ENV["PLAN_ID_PROOF"]
        save_screenshot(File.join(ENV.fetch("PLAN_ID_PROOF"), "plan-id-#{label}.png"))
      end
    end
  end

  test "PLAN-CANCEL-01 View All Plans lists the plans and choosing the current plan returns its own budget" do
    visit users_budget_path(@plan_a.public_id)
    open_plan_menu
    within("#plan-menu") { settled_click_link "View All Plans" }
    assert_current_path users_budgets_path
    assert_selector ".budget-selection-name", count: 2
    assert_selector ".budget-selection-name", text: "TEST Plan B"

    settled_click_link "TEST Plan A"
    assert_current_path users_budget_path(@plan_a.public_id)
    assert_plan_a
  end

  test "the plan menu works from the keyboard: arrows move, Escape closes and returns focus to the plan name" do
    visit users_budget_path(@plan_a.public_id)
    assert_selector "[data-controller~=menu] #plan-menu-trigger"
    find("#plan-menu-trigger").send_keys(:arrow_down)
    assert_selector "#plan-menu:not([hidden])"
    assert_equal "Plan Settings", page.evaluate_script("document.activeElement.textContent.trim()")
    page.send_keys(:arrow_down)
    assert_equal "Export Plan", page.evaluate_script("document.activeElement.textContent.trim()")
    page.send_keys(:end)
    assert_equal "Hide Amounts", page.evaluate_script("document.activeElement.textContent.trim()")
    page.send_keys(:escape)
    assert_selector "#plan-menu[hidden]", visible: :all
    assert page.evaluate_script("document.activeElement.id === 'plan-menu-trigger'"), "focus did not return to the plan name"

    page.send_keys(:arrow_down)
    page.send_keys(:arrow_down, :arrow_down, :arrow_down)
    assert_equal "TEST Plan B", page.evaluate_script("document.activeElement.querySelector('.app-shell-plan-menu__plan-name')?.textContent")
    page.send_keys(:enter)
    assert_current_path users_budget_path(@plan_b.public_id)
    assert_plan_b
  end

  test "PLAN-01 New Plan Cancel returns to its originating plan without creating anything" do
    visit users_budget_path(@plan_b.public_id)
    assert_plan_b

    assert_no_difference -> { @user.budgets.count } do
      open_plan_menu
      within("#plan-menu") { settled_click_link "Create New Plan" }
      within("#new-plan") do
        fill_in "Plan name", with: "Abandoned synthetic draft"
        if ENV["PLAN_CANCEL_PROOF"]
          save_screenshot(File.join(ENV.fetch("PLAN_CANCEL_PROOF"), "new-plan-cancel-draft.png"))
        end
        settled_click_link "Cancel"
      end
      assert_current_path users_budget_path(@plan_b.public_id)
      assert_plan_b
      page.refresh
      assert_current_path users_budget_path(@plan_b.public_id)
      assert_plan_b
      if ENV["PLAN_CANCEL_PROOF"]
        save_screenshot(File.join(ENV.fetch("PLAN_CANCEL_PROOF"), "new-plan-cancel-return.png"))
      end
    end
    assert_not @user.budgets.exists?(name: "Abandoned synthetic draft")
  end

  test "PLAN-01 and PLAN-06 Create New Plan states the audience, then opens exactly one new empty plan" do
    visit users_budget_path(@plan_a.public_id)
    open_plan_menu
    within("#plan-menu") { settled_click_link "Create New Plan" }
    assert_selector "#new_plan_name"
    assert page.evaluate_script("document.activeElement.id === 'new_plan_name'"), "focus is not in the plan name field"
    assert_text "Only you can see this plan. Budgetify does not share plans with anyone, and creating one sends no invitation."

    assert_difference -> { @user.budgets.count }, 1 do
      fill_in "Plan name", with: "TEST New Plan"
      settled_click_button_until("Create plan") { page.has_text?("Plan created.", wait: 0) }
      assert_text "Plan created."
    end
    created = @user.budgets.find_by!(name: "TEST New Plan")
    assert_current_path users_budget_path(created.public_id)
    assert_selector ".app-shell-plan-name", text: "TEST New Plan"
    assert_selector ".app-shell-empty", text: "No accounts yet."
    assert_selector ".shell-pill--zero .shell-pill-amount", text: "$0.00"
    assert_selector ".budget-grid", text: "Groceries"

    # The other plans are untouched and still switch back to their own state.
    open_plan_menu
    within("#plan-menu") { settled_click_link "TEST Plan A" }
    assert_plan_a
  end

  test "on a phone the rail's plan menu opens over the page, inside the window, and switches plans" do
    page.driver.browser.manage.window.resize_to(390, 844)
    visit users_budget_path(@plan_a.public_id)
    assert_selector ".app-shell--collapsed"
    open_plan_menu
    geometry = page.evaluate_script(<<~JS)
      (() => {
        const list = document.getElementById("plan-menu").getBoundingClientRect();
        const link = [...document.querySelectorAll("#plan-menu a")].find((a) => a.textContent.includes("TEST Plan B"));
        const r = link.getBoundingClientRect();
        const hit = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
        return { left: list.left, right: list.right, bottom: list.bottom, width: window.innerWidth,
                 height: window.innerHeight, hitsLink: link.contains(hit), linkHeight: r.height };
      })()
    JS
    assert_operator geometry["left"], :>=, 0
    assert_operator geometry["right"], :<=, geometry["width"], "the menu runs past the right edge"
    assert_operator geometry["bottom"], :<=, geometry["height"], "the menu runs past the bottom edge"
    assert geometry["hitsLink"], "the plan link is covered or clipped by the rail"
    assert_operator geometry["linkHeight"], :>=, 44
    within("#plan-menu") { settled_click_link "TEST Plan B" }
    assert_current_path users_budget_path(@plan_b.public_id)
    assert_selector ".app-shell-plan-name", text: "TEST Plan B", visible: :all
  ensure
    page.driver.browser.manage.window.resize_to(*DESKTOP_WINDOW)
  end

  private
    def assert_plan_identity_and_balances(plan, path, balances, ready_to_assign)
      assert_current_path path
      assert_selector ".app-shell-plan-name", exact_text: plan.name
      assert_selector "#plan-menu a[aria-current=true][href='#{path}']", visible: :all
      within(".app-shell-sidebar") do
        assert_selector ".app-shell-account", count: balances.length
        balances.each { |balance| assert_selector ".app-shell-account", text: balance }
      end
      assert_selector ".shell-pill-amount", exact_text: ready_to_assign
    end
end
