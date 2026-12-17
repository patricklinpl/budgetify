require "application_system_test_case"

class CategoryGroupLifecycleSystemTest < ApplicationSystemTestCase
  # CAT-05 [reference]: group rename, hide/unhide, and empty delete. The edit
  # page and inline hidden-group list are Budgetify's UI [engineering].
  test "CAT-05 rename and hide a populated group, then restore it from the hidden list" do
    travel_to Time.zone.local(2026, 12, 15, 12) do
      sign_in_to_plan
      account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 1_000_000 })
      group = @plan.category_groups.create!(name: "AUD Group")
      category = group.categories.create!(budget: @plan, name: "AUD Cat A2")
      sibling = group.categories.create!(budget: @plan, name: "AUD Cat B")
      individually_hidden = group.categories.create!(budget: @plan, name: "AUD Already Hidden", hidden: true)
      writer = TransactionWriter.new(@plan)
      purchase = writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601,
        "payee_name" => "AUD Grocer", "amount" => -200_000, "category_id" => category.public_id,
        "cleared" => "uncleared", "approved" => true))
      category.month_category_for(Date.current.beginning_of_month).update!(budgeted: 200_000)
      group_position = group.position

      open_plan
      open_group(group, "AUD Group")
      fill_in "Group name", with: "AUD Discarded"
      select "Hidden", from: "Visibility"
      click_link "Cancel", exact: true
      assert_group_total(group, "AUD Group")
      assert_equal [ "AUD Group", false ], [ group.reload.name, group.hidden ]

      open_group(group, "AUD Group")
      fill_in "Group name", with: "AUD Group R"
      assert_field "Group name", with: "AUD Group R"
      click_button "Save group"
      assert_text "Category group saved."
      assert_group_total(group, "AUD Group R")
      assert_equal "AUD Group R", group.reload.name
      open_plan
      assert_group_total(group, "AUD Group R")

      open_group(group, "AUD Group R")
      assert_no_button "Delete group"
      select "Hidden", from: "Visibility"
      click_button "Save group"
      assert_text "Category group saved."
      open_plan
      assert_no_selector "tr.data-table__group[data-group-id='#{group.public_id}']"
      assert_no_selector "tr.data-table__row", text: "AUD Cat A2"
      assert_selector ".shell-pill-amount", exact_text: "$800.00"
      click_link "Show 1 hidden group", exact: true
      assert_link "Hide hidden categories and groups", exact: true
      assert_group_total(group, "AUD Group R (hidden)")
      assert_selector "tr.data-table__row", text: "AUD Already Hidden (hidden)"
      save_screenshot("cat05_hidden_group.png")

      open_group(group, "AUD Group R")
      select "Shown in the budget", from: "Visibility"
      click_button "Save group"
      assert_text "Category group saved."
      open_plan
      assert_group_total(group, "AUD Group R")
      assert_no_link "Show 1 hidden group", exact: true
      assert_not group.reload.hidden?
      assert_equal group_position, group.position
      assert_equal [ category.id, sibling.id, individually_hidden.id ], group.categories.not_deleted.order(:position, :id).pluck(:id)
      assert individually_hidden.reload.hidden?
      assert_no_selector "tr.data-table__row", text: "AUD Already Hidden"
      assert_equal category.id, purchase.reload.category_id
      save_screenshot("cat05_restored_group.png")
    end
  end

  test "CAT-05 a hidden empty group can be restored and deleted immediately" do
    sign_in_to_plan
    group = @plan.category_groups.create!(name: "AUD Empty", hidden: true)
    open_plan
    assert_no_selector "tr.data-table__group", text: "AUD Empty"
    click_link "Show 1 hidden group", exact: true
    assert_selector "tr.data-table__group", text: "AUD Empty (hidden)"
    open_group(group, "AUD Empty")
    select "Shown in the budget", from: "Visibility"
    click_button "Save group"
    assert_text "Category group saved."
    assert_selector "tr.data-table__group", text: "AUD Empty"
    assert_not group.reload.hidden?
    open_plan
    assert_selector "tr.data-table__group", text: "AUD Empty"
    assert_no_link "Show 1 hidden group", exact: true
    open_group(group, "AUD Empty")
    assert_text "This group has no categories. It is deleted at once."
    save_screenshot("cat05_empty_group_delete.png")
    click_button "Delete group"
    assert_text "Category group deleted."
    assert group.reload.deleted?
    visit users_budget_path(@plan.public_id, hidden: 1)
    assert_no_selector "tr.data-table__group", text: "AUD Empty"
  end

  private
    def sign_in_to_plan
      user = users(:one)
      @plan = PlanLifecycle.create_plan(user, name: "Group lifecycle audit")
      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
    end

    def open_plan
      visit users_budget_path(@plan.public_id)
    end

    def open_group(group, name)
      within("tr.data-table__group[data-group-id='#{group.public_id}']") do
        find("a[aria-label='Edit group #{name}']").click
      end
      assert_selector "h1", exact_text: name
    end

    def assert_group_total(group, name)
      selector = "tr.data-table__group[data-group-id='#{group.public_id}']"
      assert_selector selector, text: name
      within(selector) do
        assert_selector "td[data-label=Assigned]", exact_text: "$200.00"
        assert_selector "td[data-label=Activity]", exact_text: "-$200.00"
        assert_selector "td[data-label=Available]", exact_text: "$0.00"
      end
      assert_selector "tr.data-table__row", text: "AUD Cat A2"
      assert_selector "tr.data-table__row", text: "AUD Cat B"
      assert_selector ".shell-pill-amount", exact_text: "$800.00"
    end
end
