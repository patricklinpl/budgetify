require "application_system_test_case"

class CategoryGroupAssignmentReturnSystemTest < ApplicationSystemTestCase
  test "CAT-06 cancel preserves the real assignment and confirm records exactly one reverse movement" do
    user, plan, cash, group, category = prepare_assignment
    original = plan.money_movements.not_deleted.sole
    before = original.attributes
    row = category.month_category_for(Date.current.beginning_of_month)
    row_before = row.attributes
    open_return
    within("#dlg-return-group-assignment[open]") do
      assert_text "Deleting AUD Temp will return $12.00 to Ready to Assign."
      assert_equal "Cancel", page.evaluate_script("document.activeElement.textContent.trim()")
      save_screenshot("cat06_regenerated_confirmation.png")
      click_button "Cancel"
    end
    assert_no_selector "#dlg-return-group-assignment[open]"
    click_button id: "plan-menu-trigger"
    within("#plan-menu") { click_button "Hide Amounts" }
    within("#hide-amounts-dialog") { click_button "Continue" }
    assert_selector "html[data-amounts-masked]", visible: :all
    click_button "Delete group", exact: true
    within("#dlg-return-group-assignment[open]") do
      assert_text "Deleting AUD Temp will return ••••• to Ready to Assign."
      assert_no_text "$12.00"
      save_screenshot("cat06_regenerated_masked.png")
      click_button "Cancel"
    end
    click_button id: "plan-menu-trigger"
    within("#plan-menu") { click_button "Unhide Amounts" }
    visit users_budget_path(plan.public_id)
    assert_selector ".shell-pill-amount", exact_text: "$978.00"
    assert_not group.reload.deleted?
    assert_not category.reload.deleted?
    assert_equal row_before, row.reload.attributes
    assert_equal [ before ], plan.money_movements.not_deleted.map(&:attributes)
    open_return
    click_button "Delete group and return money"
    assert_text "Assigned money returned to Ready to Assign."
    assert_selector ".shell-pill-amount", exact_text: "$990.00"
    visit users_budget_path(plan.public_id)
    assert_selector ".shell-pill-amount", exact_text: "$990.00"
    assert_no_selector "tr.data-table__group", text: "AUD Temp"
    assert_no_selector "tr.data-table__row", text: "AUD Cat D"
    assert group.reload.deleted?
    assert category.reload.deleted?
    assert_not MonthCategory.exists?(row.id)
    assert_equal 990_000, cash.reload.balance
    assert_equal before, original.reload.attributes
    returned = plan.money_movements.not_deleted.where.not(id: original.id).sole
    assert_equal [ category.id, nil, 12_000, original.month, user.id ],
      [ returned.from_category_id, returned.to_category_id, returned.amount, returned.month, returned.performed_by_user_id ]
    assert_not_equal original.money_movement_group_id, returned.money_movement_group_id
    save_screenshot("cat06_regenerated_returned.png")
    visit moves_users_budget_path(plan.public_id)
    assert_text "Assigned: AUD Cat D"
    assert_text "Removed: AUD Cat D"
  ensure
    page.execute_script("window.localStorage.removeItem('budgetify.hideAmounts')")
  end

  test "CAT-06 stale confirmation refuses after a second tab changes a $12 assignment to $13" do
    _user, plan, cash, group, category = prepare_assignment
    open_return
    assert_selector "#dlg-return-group-assignment[open]", text: "$12.00"
    original = current_window
    second = open_new_window
    begin
      switch_to_window(second)
      visit users_budget_path(plan.public_id)
      edit_assignment(category, "13")
      assert_selector ".shell-pill-amount", exact_text: "$977.00"
      snapshot = -> { [ group.reload.attributes, category.reload.attributes, cash.reload.balance,
        category.month_category_for(Date.current.beginning_of_month).attributes, plan.money_movements.order(:id).map(&:attributes),
        plan.money_movement_groups.order(:id).map(&:attributes), plan.reload.server_knowledge ] }
      before = snapshot.call
      switch_to_window(original)
      within("#dlg-return-group-assignment[open]") do
        assert_text "$12.00"
        click_button "Delete group and return money"
      end
      assert_text "This group's assignment can't be returned here."
      assert_equal before, snapshot.call
      save_screenshot("cat06_regenerated_stale.png")
      visit users_budget_path(plan.public_id)
      assert_selector ".shell-pill-amount", exact_text: "$977.00"
      assert_button "Edit assigned for AUD Cat D: $13.00", exact: true
    ensure
      switch_to_window(original)
      second.close
    end
  end

  private
    def prepare_assignment
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Group return audit")
      cash = Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 990_000 })
      group = plan.category_groups.create!(name: "AUD Temp")
      category = group.categories.create!(budget: plan, name: "AUD Cat D")
      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit users_budget_path(plan.public_id)
      assert_selector ".shell-pill-amount", exact_text: "$990.00"
      edit_assignment(category, "12")
      assert_selector ".shell-pill-amount", exact_text: "$978.00"
      [ user, plan, cash, group, category ]
    end

    def edit_assignment(category, value)
      assert_selector "[data-controller~=field][data-field-ready=true]", minimum: 1, visible: :all
      find("[data-testid='assigned-editor-#{category.public_id}']").click
      field = find_field("Assigned for AUD Cat D")
      field.set(value)
      assert_field "Assigned for AUD Cat D", with: value
      field.send_keys(:enter)
      assert_text "AUD Cat D assigned $#{value}.00"
    end

    def open_return
      find("a[aria-label='Edit group AUD Temp']").click
      assert_selector '[data-controller="dialog"][data-dialog-ready=true]'
      click_button "Delete group", exact: true
    end
end
