require "application_system_test_case"

class CategoryCreationSystemTest < ApplicationSystemTestCase
  # #56 CAT-01 [reference T]: create a group and a category through the plan
  # page and commit an Assigned edit; the category and group totals update
  # together. Validation messages, Cancel writing nothing and the new group's
  # top placement are the reference behavior captured 2026-12-14
  # (fixtures/undocumented/categories). Invalid-input, reload and isolation
  # cases are P in the audit and live in the integration suite.
  test "create a group and category, then assign: totals move together" do
    travel_to Time.zone.local(2026, 12, 15, 12) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Creation audit")
      Account.open!(budget: plan, attributes: { "name" => "Everyday Checking", "type" => "checking", "balance" => 1_000_000 })
      Account.open!(budget: plan, attributes: { "name" => "Visa", "type" => "creditCard", "balance" => 0 })

      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit users_budget_path(plan.public_id)

      # Credit Card Payments is system-managed: no Add Category (+) there
      # (#56 CAT-01 [engineering], paired-payment invariant).
      assert_no_selector 'button[aria-label="Add Category to Credit Card Payments"]'
      assert_selector 'button[aria-label="Add Category to Bills"]'

      # Cancel writes nothing and sends no request worth observing.
      click_button "Add Category Group"
      fill_in "Group Name", with: "AUD Group"
      within("#dlg-add-category-group") { click_button "Cancel" }
      assert_no_selector "tr.data-table__group", text: "AUD Group"
      assert_equal 0, plan.category_groups.where(name: "AUD Group").count

      click_button "Add Category Group"
      fill_in "Group Name", with: "AUD Group"
      save_screenshot("cat01_add_group_dialog.png")
      within("#dlg-add-category-group") { click_button "OK" }
      assert_text "Category group added."
      group = plan.category_groups.find_by!(name: "AUD Group")
      assert_selector "tr.data-table__group", text: "AUD Group"
      assert first("tr.data-table__group").text.start_with?("AUD Group "), "new group should be the grid's first group row"
      save_screenshot("cat01_group_at_top.png")
      within("tr.data-table__group", text: "AUD Group") do
        assert_selector "td[data-label=Assigned]", exact_text: "$0.00"
        assert_selector "td[data-label=Available]", exact_text: "$0.00"
      end

      click_button "Add Category Group"
      fill_in "Group Name", with: "AUD Group"
      within("#dlg-add-category-group") { click_button "OK" }
      assert_text "This group name already exists"
      save_screenshot("cat01_group_duplicate_error.png")
      assert_equal 1, plan.category_groups.where(name: "AUD Group").count
      within("#dlg-add-category-group") { click_button "Cancel" }

      click_button "Add Category Group"
      fill_in "Group Name", with: ""
      within("#dlg-add-category-group") { click_button "OK" }
      assert_text "The group name is required."
      assert_equal 1, plan.category_groups.where(name: "AUD Group").count
      within("#dlg-add-category-group") { click_button "Cancel" }

      find('button[aria-label="Add Category to AUD Group"]').click
      fill_in "Category Name", with: "AUD Cat A"
      within("#dlg-add-category-#{group.public_id}") { click_button "OK" }
      assert_text "Category added."
      category = group.categories.find_by!(name: "AUD Cat A")
      within("tr.data-table__row", text: "AUD Cat A") do
        assert_button "Edit assigned for AUD Cat A: $0.00", exact: true
        assert_selector "td[data-label=Available]", text: "$0.00"
      end
      save_screenshot("cat01_category_added.png")

      # The reference places the next Add Category above the first
      # (add_category/create_cat_b.json, captured 2026-12-14) [reference].
      find('button[aria-label="Add Category to AUD Group"]').click
      fill_in "Category Name", with: "AUD Cat B"
      within("#dlg-add-category-#{group.public_id}") { click_button "OK" }
      assert_text "Category added."
      within("tr.data-table__group", text: "AUD Group") do
        assert_selector "td[data-label=Assigned]", exact_text: "$0.00"
      end
      assert_selector "tr.data-table__row", text: "AUD Cat B"
      assert_selector "tr.data-table__row", text: "AUD Cat A"
      assert page.text.index("AUD Cat B") < page.text.index("AUD Cat A"), "AUD Cat B should sit above AUD Cat A"
      visit users_budget_path(plan.public_id)
      assert_selector "tr.data-table__row", text: "AUD Cat B"
      assert page.text.index("AUD Cat B") < page.text.index("AUD Cat A"), "the reload keeps the reference order"

      find('button[aria-label="Add Category to AUD Group"]').click
      fill_in "Category Name", with: "AUD Cat A"
      within("#dlg-add-category-#{group.public_id}") { click_button "OK" }
      assert_text "A category with this name already exists in this group"
      assert_equal 1, group.categories.where(name: "AUD Cat A").count
      within("#dlg-add-category-#{group.public_id}") { click_button "Cancel" }

      find('button[aria-label="Add Category to AUD Group"]').click
      fill_in "Category Name", with: ""
      within("#dlg-add-category-#{group.public_id}") { click_button "OK" }
      assert_text "The category name is required."
      within("#dlg-add-category-#{group.public_id}") { click_button "Cancel" }

      # The assigned commit: category and group totals move together.
      assert_selector "[data-controller~=field][data-field-ready=true]", minimum: 1, visible: :all
      find("[data-testid='assigned-editor-#{category.public_id}']").click
      field = find_field("Assigned for AUD Cat A")
      field.set("100")
      field.send_keys(:tab)
      assert_text "AUD Cat A assigned $100.00"
      assert_equal 100_000, category.reload.month_category_for(Date.current.beginning_of_month).budgeted
      within("tr.data-table__row", text: "AUD Cat A") do
        assert_button "Edit assigned for AUD Cat A: $100.00", exact: true
        assert_selector "td[data-label=Available]", text: "$100.00"
      end
      within("tr.data-table__group", text: "AUD Group") do
        assert_selector "td[data-label=Assigned]", exact_text: "$100.00"
        assert_selector "td[data-label=Available]", exact_text: "$100.00"
      end
      assert_selector ".shell-pill-amount", exact_text: "$900.00"
      save_screenshot("cat01_assigned_commit.png")

      # Reload keeps everything.
      visit users_budget_path(plan.public_id)
      assert_selector "tr.data-table__row", text: "AUD Cat A"
      within("tr.data-table__group", text: "AUD Group") do
        assert_selector "td[data-label=Assigned]", exact_text: "$100.00"
      end
      assert_selector ".shell-pill-amount", exact_text: "$900.00"
    end
  end
end
