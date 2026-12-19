require "application_system_test_case"

# Report filter picker (#312): search, group checkbox, Select All/None, Cancel
# restores what was ticked when the panel opened, Done applies.
class ReflectTrendsPickerTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Picker plan")
    group = @plan.category_groups.create!(name: "Test Needs")
    @pellets = group.categories.create!(budget: @plan, name: "Pellets")
    @petrol = group.categories.create!(budget: @plan, name: "Petrol")
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit users_budget_reflect_trends_path(@plan.public_id)
    assert_selector "#trends-categories[data-popover-ready=true]"
    find("#trends-categories summary").click
    assert_selector "#trends-categories[open][data-filter-picker-ready=true]"
  end

  test "search hides non-matching categories and a group checkbox ticks its visible children" do
    click_button "Select None"
    find("#trends-categories input[type=search]").set("pell")
    assert_selector "#trends-categories label[data-label=pellets]", visible: :visible
    assert_no_selector "#trends-categories label[data-label=petrol]", visible: :visible
    find("#trends-categories legend", text: "Test Needs").find("input[type=checkbox]").check
    assert find("#trends-categories input[value='#{@pellets.public_id}']").checked?
    assert_not find("#trends-categories input[value='#{@petrol.public_id}']", visible: :all).checked?
  end

  test "searching makes the group checkbox describe and toggle only its visible children" do
    click_button "Select None"
    picker = find("#trends-categories")
    search = picker.find("input[type=search]")
    search.set("pell")
    assert_no_selector "#trends-categories label[data-label=petrol]"
    head = picker.find("legend", text: "Test Needs").find("input[type=checkbox]")
    pellets = picker.find("input[value='#{@pellets.public_id}']")
    petrol = picker.find("input[value='#{@petrol.public_id}']", visible: :all)
    head.click
    assert pellets.checked?
    assert_not petrol.checked?
    save_screenshot("reflect-search-group-selected.png")
    head.send_keys :space
    assert_not pellets.checked?, "the second toggle should deselect the visible category"
    assert_not petrol.checked?
    assert_not head.checked?
    save_screenshot("reflect-search-group-cleared.png")

    head.click
    search.set("")
    assert_selector "#trends-categories label[data-label=petrol]"
    assert head.evaluate_script("this.indeterminate"), "clearing the search restores the mixed whole-group state"
    assert pellets.checked?
    assert_not petrol.checked?
    save_screenshot("reflect-search-group-whole-group.png")

    petrol.check
    search.set("pell")
    head.send_keys :space
    assert_not pellets.checked?
    assert petrol.checked?, "a checked category hidden by the search stays selected"
    within("#trends-categories") { click_button "Done" }
    assert_selector "#trends-categories summary", exact_text: "1 Selected Categories"
    find("#trends-categories summary").click
    assert find("#trends-categories input[value='#{@petrol.public_id}']").checked?
    assert_not find("#trends-categories input[value='#{@pellets.public_id}']").checked?
  end

  test "Select All and Select None, Cancel puts back the opening state, Done applies the filter" do
    assert find("#trends-categories input[value='#{@petrol.public_id}']").checked? # everything is selected by default
    click_button "Select None"
    assert_not find("#trends-categories input[value='#{@petrol.public_id}']").checked?
    click_button "Select All"
    assert find("#trends-categories input[value='#{@petrol.public_id}']").checked?
    click_button "Select None"
    find("#trends-categories input[value='#{@pellets.public_id}']").check
    click_button "Cancel"
    assert_no_selector "#trends-categories[open]"
    assert_selector "#trends-categories[data-popover-ready=true]"
    find("#trends-categories summary").click
    assert find("#trends-categories input[value='#{@petrol.public_id}']").checked?, "Cancel restores the opening state"
    click_button "Select None"
    find("#trends-categories input[value='#{@pellets.public_id}']").check
    within("#trends-categories") { click_button "Done" }
    assert_current_path(/filtered=1/)
    assert_selector "#trends-categories summary", text: "1 Selected Categories"
  end

  test "shared picker moves focus inside and Escape discards a staged search and selection" do
    assert_selector "#trends-categories-panel[role=dialog]"
    assert_selector "#trends-categories input[type=search]:focus"
    click_button "Select None"
    find("#trends-categories input[type=search]").set("pell")
    page.send_keys :escape
    assert_no_selector "#trends-categories[open]"
    assert_selector "#trends-categories summary[aria-expanded=false]:focus"
    assert_selector "#trends-categories[data-popover-ready=true]"
    find("#trends-categories summary").click
    assert_equal "", find("#trends-categories input[type=search]").value
    assert find("#trends-categories input[value='#{@petrol.public_id}']").checked?
    assert_no_current_path(/filtered=1/)
  end

  test "opening Accounts dismisses Categories and its staged changes do not leak into Done" do
    click_button "Select None"
    find("#trends-accounts summary").click
    assert_no_selector "#trends-categories[open]"
    assert_selector "#trends-accounts[open] #trends-accounts-panel[role=dialog]"
    assert_selector "#trends-accounts input[type=search]:focus"
    within("#trends-accounts") { click_button "Done" }
    assert_current_path(/filtered=1/)
    assert_selector "#trends-categories summary", text: "All Categories"
    assert_selector "#trends-categories[data-popover-ready=true]"
    find("#trends-categories summary").click
    assert find("#trends-categories input[value='#{@petrol.public_id}']").checked?
  end

  test "tabbing from a staged Categories checkbox to Accounts and pressing ArrowDown discards the draft" do
    petrol = find("#trends-categories input[value='#{@petrol.public_id}']")
    assert petrol.checked?
    petrol.send_keys :space
    assert_not petrol.checked?
    assert_selector "#trends-categories input[value='#{@petrol.public_id}']:focus"

    # Follow the actual tab order through the remaining Categories controls.
    30.times do
      break if has_selector?("#trends-accounts summary:focus", wait: 0)

      page.send_keys :tab
    end
    assert_selector "#trends-accounts summary:focus"
    page.send_keys :arrow_down
    assert_selector "#trends-accounts[open] input[type=search]:focus"
    assert_no_selector "#trends-categories[open]"
    assert find("#trends-categories input[value='#{@petrol.public_id}']", visible: :all).checked?

    within("#trends-accounts") { click_button "Done" }
    assert_current_path(/filtered=1/)
    assert_selector "#trends-categories summary", text: "All Categories"
  end

  test "the two shared pickers stay inside a 390px viewport with no added horizontal overflow" do
    page.driver.browser.manage.window.resize_to(390, 844)
    visit users_budget_reflect_trends_path(@plan.public_id)
    closed_overflow = page.evaluate_script("document.documentElement.scrollWidth - document.documentElement.clientWidth")
    %w[categories accounts].each do |kind|
      id = "trends-#{kind}"
      assert_selector "##{id}[data-popover-ready=true]"
      find("##{id} summary").click
      assert_selector "##{id}[open]"
      fit = page.evaluate_script(<<~JS)
        (() => {
          const pick = document.getElementById(#{id.to_json});
          const panel = pick.querySelector('[data-popover-target=panel]');
          const box = panel.getBoundingClientRect();
          const trigger = pick.querySelector('summary').getBoundingClientRect();
          const pointer = parseFloat(panel.style.getPropertyValue('--popover-arrow')) + box.left;
          const root = document.documentElement;
          return [box.left, box.right, box.top, box.bottom, root.clientWidth, innerHeight, root.scrollWidth - root.clientWidth, Math.abs(pointer - (trigger.left + trigger.width / 2))];
        })()
      JS
      left, right, top, bottom, width, height, overflow, pointer_delta = fit
      assert_operator left, :>=, 0, kind
      assert_operator right, :<=, width + 1, kind
      assert_operator top, :>=, 0, kind
      assert_operator bottom, :<=, height + 1, kind
      assert_operator overflow, :<=, closed_overflow, kind
      assert_operator pointer_delta, :<=, 6, kind
      page.send_keys :escape
      assert_no_selector "##{id}[open]"
    end
  ensure
    page.driver.browser.manage.window.resize_to(*DESKTOP_WINDOW)
  end
  end
