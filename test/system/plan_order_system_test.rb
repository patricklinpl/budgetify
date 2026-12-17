require "application_system_test_case"

# Reordering with the Move button: pointer drag, keyboard, Escape, Undo and the
# edit page, in the real app (#411). Synthetic data.
class PlanOrderSystemTest < ApplicationSystemTestCase
  setup do
    user = users(:one)
    @plan = user.budgets.create!(name: "Order system")
    Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 500_000 })
    @needs = group("Needs", "Groceries", "Transport", "Health")
    @wants = group("Wants", "Dining", "Vacation")
    MonthAssignment.set!(budget: @plan, category: cat("Vacation"), month: Date.current.beginning_of_month, amount: 10_000, user: user)
    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit users_budget_path(@plan.public_id)
    assert_selector "button[aria-label='Move Groceries']"
  end

  def group(name, *categories)
    @plan.category_groups.create!(name: name).tap { |g| categories.each { |c| g.categories.create!(budget: @plan, name: c) } }
  end

  def cat(name) = @plan.categories.not_deleted.find_by!(name: name)
  def stored(group) = Category.not_deleted.where(category_group_id: group.id).in_plan_order.pluck(:name)
  def shown = all("button[data-move-name]", visible: true).map { |b| b["data-move-name"] }
  def button(name) = find("button[aria-label='Move #{name}']")


  test "keyboard: Enter picks up, Down passes into the next group, Enter drops; the focus stays on the button after the reload" do
    button("Health").send_keys(:enter)
    assert_selector "[data-plan-order-target=status]", text: "Health picked up, 3 of 3 in Needs"
    button("Health").send_keys(:down)
    assert_selector "[data-plan-order-target=status]", text: "Health, 1 of 3 in Wants"
    button("Health").send_keys(:down)
    assert_selector "[data-plan-order-target=status]", text: "Health, 2 of 3 in Wants"
    button("Health").send_keys(:enter)
    assert_text "Moved Health to Wants."
    assert_equal [ "Dining", "Health", "Vacation" ], stored(@wants)
    assert_equal [ "Groceries", "Transport" ], stored(@needs)
    assert_equal "Move Health", page.evaluate_script("document.activeElement.getAttribute('aria-label')")
    assert_selector ".data-table__group", text: "Wants"
    within("tr.data-table__group[data-group-id='#{@wants.public_id}']") { assert_text "$10.00" }
    within("tr.data-table__group[data-group-id='#{@needs.public_id}']") { assert_text "$0.00" }
  end

  test "keyboard: Escape puts the row back and saves nothing; Space also picks up and drops" do
    button("Groceries").send_keys(:space)
    button("Groceries").send_keys(:down)
    assert_selector "[data-plan-order-target=status]", text: "Groceries, 2 of 3 in Needs"
    button("Groceries").send_keys(:escape)
    assert_selector "[data-plan-order-target=status]", text: "Groceries put back."
    assert_equal [ "Needs", "Groceries", "Transport", "Health", "Wants", "Dining", "Vacation" ], shown
    assert_equal [ "Groceries", "Transport", "Health" ], stored(@needs)

    button("Groceries").send_keys(:space)
    button("Groceries").send_keys(:down)
    button("Groceries").send_keys(:space)
    assert_text "Moved Groceries."
    assert_equal [ "Transport", "Groceries", "Health" ], stored(@needs)
  end

  test "keyboard: a group moves with its rows and a reorder keeps Undo disabled" do
    button("Wants").send_keys(:enter)
    button("Wants").send_keys(:up)
    assert_selector "[data-plan-order-target=status]", text: "Wants, 1 of 2"
    button("Wants").send_keys(:enter)
    assert_text "Moved the Wants group."
    assert_equal [ "Wants", "Dining", "Vacation", "Needs", "Groceries", "Transport", "Health" ], shown
    assert_equal [ "Wants", "Needs" ], @plan.category_groups.not_deleted.where(internal: false).in_plan_order.pluck(:name)
    assert_no_selector "button:not([disabled])", text: "Undo"
  end

  test "pointer: dragging the button shows a line and drops the category in the other group, then Undo returns it" do
    browser = page.driver.browser
    target = find("tr.data-table__row:has(.budget-grid__label)", text: "Transport", match: :first)
    browser.action.move_to(button("Vacation").native).click_and_hold.move_to(target.native, 0, -10).perform
    assert_selector ".plan-order__line", visible: :visible
    browser.action.release.perform
    assert_text "Moved Vacation to Needs."
    assert_equal [ "Groceries", "Vacation", "Transport", "Health" ], stored(@needs)
    assert_equal [ "Dining" ], stored(@wants)
    click_button "Undo"
    assert_text "Undid moving the category."
    assert_equal [ "Dining", "Vacation" ], stored(@wants)
  end

  test "pointer: a drop outside the table, or Escape during the drag, changes nothing" do
    browser = page.driver.browser
    browser.action.move_to(button("Groceries").native).click_and_hold.move_to(find("h1").native).release.perform
    assert_equal [ "Groceries", "Transport", "Health" ], stored(@needs)
    assert_no_text "Moved Groceries"

    target = find("tr.data-table__row:has(.budget-grid__label)", text: "Health", match: :first)
    browser.action.move_to(button("Groceries").native).click_and_hold.move_to(target.native, 0, 4).perform
    browser.action.send_keys(:escape).perform
    browser.action.release.perform
    assert_equal [ "Groceries", "Transport", "Health" ], stored(@needs)
  end

  test "pointer: a group drops in front of another group" do
    browser = page.driver.browser
    target = find("tr.data-table__group[data-group-id='#{@needs.public_id}']")
    browser.action.move_to(button("Wants").native).click_and_hold.move_to(target.native, 0, -4).release.perform
    assert_text "Moved the Wants group."
    assert_equal [ "Wants", "Needs" ], @plan.category_groups.not_deleted.where(internal: false).in_plan_order.pluck(:name)
  end

  test "the edit page offers the same move without JavaScript's help: Group and Place after" do
    visit edit_users_budget_category_path(@plan.public_id, cat("Vacation").public_id)
    select "Needs", from: "Group"
    select "Transport", from: "Place after"
    click_button "Move category"
    assert_text "Moved Vacation to Needs."
    assert_equal [ "Groceries", "Transport", "Vacation", "Health" ], stored(@needs)
    visit edit_users_budget_category_group_path(@plan.public_id, @wants.public_id)
    select "At the top of the plan", from: "Place after"
    click_button "Move group"
    assert_text "Moved the Wants group."
    assert_equal "Wants", @plan.category_groups.not_deleted.where(internal: false).in_plan_order.first.name
  end

  test "a refused move shows the reason and the stored order" do
    @needs.categories.create!(budget: @plan, name: "vacation")
    visit users_budget_path(@plan.public_id)
    button("Vacation").send_keys(:enter)
    2.times { button("Vacation").send_keys(:up) }
    button("Vacation").send_keys(:enter)
    assert_text PlanOrder::NAME_TAKEN
    assert_equal [ "Dining", "Vacation" ], stored(@wants)
  end

  def status = find("[data-plan-order-target=status]", visible: :all).text(:all)

  test "keyboard: a held row moved into a collapsed group opens it and stays visible; the keys keep working and the group stays open after the drop" do
    find("button[aria-label='Toggle group Wants']").click
    assert_no_selector "button[aria-label='Move Dining']"
    button("Health").send_keys(:enter)
    button("Health").send_keys(:down)
    assert_selector "[data-plan-order-target=status]", text: "Health, 1 of 3 in Wants"
    assert_selector "button[aria-label='Move Health']", visible: :visible
    assert_equal "Move Health", page.evaluate_script("document.activeElement.getAttribute('aria-label')")
    assert_selector "button[aria-label='Toggle group Wants'][aria-expanded=true]"
    button("Health").send_keys(:down)
    assert_selector "[data-plan-order-target=status]", text: "Health, 2 of 3 in Wants"
    button("Health").send_keys(:enter)
    assert_text "Moved Health to Wants."
    assert_equal [ "Dining", "Health", "Vacation" ], stored(@wants)
    assert_selector "button[aria-label='Toggle group Wants'][aria-expanded=true]"
    assert_selector "button[aria-label='Move Dining']"
  end

  test "keyboard: Escape from a collapsed group puts the row and the collapsed state back" do
    find("button[aria-label='Toggle group Wants']").click
    button("Health").send_keys(:enter)
    button("Health").send_keys(:down)
    button("Health").send_keys(:escape)
    assert_selector "[data-plan-order-target=status]", text: "Health put back."
    assert_selector "button[aria-label='Toggle group Wants'][aria-expanded=false]"
    assert_no_selector "button[aria-label='Move Dining']"
    assert_equal [ "Groceries", "Transport", "Health" ], stored(@needs)
  end

  test "keyboard: losing focus without a drop puts the row back, says so, and the keys work again" do
    button("Groceries").send_keys(:enter)
    button("Groceries").send_keys(:down)
    assert_selector "[data-plan-order-target=status]", text: "Groceries, 2 of 3 in Needs"
    page.execute_script("document.activeElement.blur()") # focus leaves without Tab
    assert_selector "[data-plan-order-target=status]", text: "Groceries put back, because focus left the Move button."
    assert_equal [ "Needs", "Groceries", "Transport", "Health", "Wants", "Dining", "Vacation" ], shown
    assert_equal [ "Groceries", "Transport", "Health" ], stored(@needs)
    button("Transport").send_keys(:enter)
    assert_selector "[data-plan-order-target=status]", text: "Transport picked up, 2 of 3 in Needs"
    button("Transport").send_keys(:up)
    button("Transport").send_keys(:enter)
    assert_text "Moved Transport."
    assert_equal [ "Transport", "Groceries", "Health" ], stored(@needs)
  end

  test "keyboard: Escape after crossing two groups puts everything back" do
    @plan.category_groups.create!(name: "Savings").categories.create!(budget: @plan, name: "Cushion")
    visit users_budget_path(@plan.public_id)
    button("Health").send_keys(:enter)
    4.times { button("Health").send_keys(:down) }
    assert_selector "[data-plan-order-target=status]", text: "Health, 1 of 2 in Savings"
    button("Health").send_keys(:escape)
    assert_selector "[data-plan-order-target=status]", text: "Health put back."
    assert_equal [ "Needs", "Groceries", "Transport", "Health", "Wants", "Dining", "Vacation", "Savings", "Cushion" ], shown
    assert_equal [ "Groceries", "Transport", "Health" ], stored(@needs)
  end

  test "pointer: the page scrolls slowly near the bottom edge during a drag and stops on Escape" do
    long = @plan.category_groups.create!(name: "Long")
    60.times { |i| long.categories.create!(budget: @plan, name: "Item #{i}") }
    page.driver.browser.manage.window.resize_to(1000, 500)
    visit users_budget_path(@plan.public_id)
    page.execute_script("window.scrollTo(0, 0)")
    browser = page.driver.browser
    browser.action.move_to(button("Groceries").native).click_and_hold.perform
    height = page.evaluate_script("window.innerHeight")
    left = page.evaluate_script("document.querySelector(\"button[aria-label='Move Groceries']\").getBoundingClientRect().left + 16")
    browser.action.move_to_location(left.to_i, height - 10).perform
    assert_selector ".plan-order__line", visible: :visible
    start = page.evaluate_script("window.scrollY")
    sleep 1
    scrolled = page.evaluate_script("window.scrollY")
    assert_operator scrolled, :>, start + 100
    assert_operator scrolled, :<, start + 1500 # slow: a few hundred px a second
    browser.action.send_keys(:escape).perform
    sleep 0.3
    stopped = page.evaluate_script("window.scrollY")
    sleep 0.5
    assert_equal stopped, page.evaluate_script("window.scrollY")
    browser.action.release.perform
    assert_equal [ "Groceries", "Transport", "Health" ], stored(@needs)
  ensure
    page.driver.browser.manage.window.resize_to(*DESKTOP_WINDOW)
  end

  test "after a keyboard move on a long plan the moved row is in view" do
    long = @plan.category_groups.create!(name: "Long")
    60.times { |i| long.categories.create!(budget: @plan, name: "Item #{i}") }
    page.driver.browser.manage.window.resize_to(1000, 500)
    visit users_budget_path(@plan.public_id)
    button("Item 59").native.location_once_scrolled_into_view
    button("Item 59").send_keys(:enter)
    button("Item 59").send_keys(:up)
    assert_selector "[data-plan-order-target=status]", text: "Item 59, 59 of 60 in Long"
    button("Item 59").send_keys(:enter)
    assert_text "Moved Item 59."
    rect = "JSON.stringify(document.querySelector(\"button[aria-label='Move Item 59']\").getBoundingClientRect().toJSON())"
    assert_selector "button[aria-label='Move Item 59']"
    top = bottom = nil
    20.times do # Turbo scrolls to the top first; the row is brought into view just after.
      top, bottom = JSON.parse(page.evaluate_script(rect)).values_at("top", "bottom")
      break if top >= 0 && bottom <= page.evaluate_script("window.innerHeight") + 1
      sleep 0.2
    end
    assert_operator top, :>=, 0
    assert_operator bottom, :<=, page.evaluate_script("window.innerHeight") + 1
  ensure
    page.driver.browser.manage.window.resize_to(*DESKTOP_WINDOW)
  end

  test "a phone-width page moves with the keyboard" do
    page.driver.browser.manage.window.resize_to(390, 900)
    visit users_budget_path(@plan.public_id)
    button("Transport").send_keys(:enter)
    button("Transport").send_keys(:up)
    button("Transport").send_keys(:enter)
    assert_text "Moved Transport."
    assert_equal [ "Transport", "Groceries", "Health" ], stored(@needs)
  ensure
    page.driver.browser.manage.window.resize_to(*DESKTOP_WINDOW)
  end
end
