require "application_system_test_case"

# #71/#64: the existing report range controls use the shared anchored panel.
class ReflectRangePopoverTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Date range proof")
    @checking = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  test "range focus moves to presets, Escape restores the trigger, and a keyboard switch dismisses it" do
    visit users_budget_reflect_trends_path(@plan.public_id)
    selector = ".reflect-range__menu"
    assert_selector "#trends-accounts[data-popover-ready=true]"
    find("#{selector} summary").click
    assert_selector "#{selector}[open]"
    assert_selector "#{selector} .reflect-presets a:focus", text: "This Month"
    page.send_keys :tab
    assert_selector "#{selector} .reflect-presets a:focus", text: "Last 3 Months"
    page.send_keys :escape
    assert_no_selector "#{selector}[open]"
    assert_selector "#{selector} summary[aria-expanded=false]:focus"
    assert_no_current_path(/range=|start=/)

    page.send_keys :arrow_down
    assert_selector "#{selector}[open] .reflect-presets a:focus", text: "This Month"
    20.times do
      break if has_selector?("#trends-categories summary:focus", wait: 0)

      page.send_keys :tab
    end
    assert_selector "#trends-categories summary:focus"
    page.send_keys :arrow_down
    assert_selector "#trends-categories[open] input[type=search]:focus"
    assert_no_selector "#{selector}[open]"
  end

  test "all three report consumers can open the panel and outside click leaves the range unchanged" do
    paths = [ users_budget_reflect_trends_path(@plan.public_id), users_budget_reflect_income_expense_path(@plan.public_id), users_budget_reflect_net_worth_path(@plan.public_id) ]
    paths.each do |path|
      visit path
      assert_selector ".reflect-range__menu[data-popover-ready=true]"
      find(".reflect-range__menu summary").click
      assert_selector ".reflect-range__panel[role=dialog] a:focus", text: "This Month"
      find("main h2").click
      assert_no_selector ".reflect-range__menu[open]"
      assert_current_path path
    end
  end

  test "custom Apply and a preset keep the current account filter" do
    visit users_budget_reflect_net_worth_path(@plan.public_id, start: "2026-10", end: "2026-11", filtered: "1", accounts: [ @checking.public_id ])
    assert_selector ".reflect-range__menu[data-popover-ready=true]"
    find(".reflect-range__menu summary").click
    within(".reflect-range__panel") do
      assert_field "Custom: start month", with: "2026-10"
      assert_field "End month", with: "2026-11"
      click_button "Apply"
    end
    assert_text "October 2026"
    assert_selector ".reflect-range__menu summary", text: "Oct 2026 – Nov 2026"
    assert_selector "#net-worth-accounts summary", text: "1 Selected Accounts"
    find(".reflect-range__menu summary").click
    within(".reflect-range__panel") { click_link "This Month" }
    assert_current_path(/range=this_month/)
    assert_selector "#net-worth-accounts summary", text: "1 Selected Accounts"
  end

  test "the long custom panel fits and can scroll inside a short phone viewport" do
    page.driver.browser.manage.window.resize_to(390, 680)
    visit users_budget_reflect_trends_path(@plan.public_id)
    closed_overflow = page.evaluate_script("document.documentElement.scrollWidth - document.documentElement.clientWidth")
    assert_selector ".reflect-range__menu[data-popover-ready=true]"
    find(".reflect-range__menu summary").click
    assert_selector ".reflect-range__menu[open] .reflect-range__panel"
    left, right, top, bottom, width, height, overflow, client, scroll = page.evaluate_script(<<~JS)
      (() => {
        const panel = document.querySelector('.reflect-range__panel');
        const box = panel.getBoundingClientRect();
        const body = panel.querySelector('.reflect-range__body');
        const root = document.documentElement;
        return [box.left, box.right, box.top, box.bottom, root.clientWidth, innerHeight,
                root.scrollWidth - root.clientWidth, body.clientHeight, body.scrollHeight];
      })()
    JS
    assert_operator left, :>=, 0
    assert_operator right, :<=, width + 1
    assert_operator top, :>=, 0
    assert_operator bottom, :<=, height + 1
    assert_operator overflow, :<=, closed_overflow
    assert_operator scroll, :>, client
    within(".reflect-range__panel") { click_button "Apply" }
    assert_current_path(/start=.*end=|end=.*start=/)
  ensure
    page.driver.browser.manage.window.resize_to(*DESKTOP_WINDOW)
  end
end
