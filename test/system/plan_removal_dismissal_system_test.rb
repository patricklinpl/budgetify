require "application_system_test_case"

class PlanRemovalDismissalSystemTest < ApplicationSystemTestCase
  test "DLG-02 and DLG-07 migration confirmation requires a destination and dismissal preserves drafts" do
    user = users(:one)
    plan = PlanLifecycle.create_plan(user, name: "Removal dismissal proof")
    group = plan.category_groups.create!(name: "Source group")
    source = group.categories.create!(budget: plan, name: "Source category")
    receiving_group = plan.category_groups.create!(name: "Receiving group")
    destination = receiving_group.categories.create!(budget: plan, name: "Destination")
    account = Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    assignment = source.month_category_for(Date.current.beginning_of_month)
    assignment.update!(budgeted: 30_000)
    writer = TransactionWriter.new(plan)
    purchase = writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601,
      "payee_name" => "Sample shop", "amount" => -10_000, "category_id" => source.public_id,
      "cleared" => "uncleared", "approved" => true))
    before = snapshot(plan, group, source, destination, assignment, purchase)

    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path

    [
      [ "category", edit_users_budget_category_path(plan.public_id, source.public_id), "Delete Category", "Category name", source.name ],
      [ "group", edit_users_budget_category_group_path(plan.public_id, group.public_id), "Delete Category Group", "Group name", group.name ]
    ].each do |kind, path, trigger, field, original_name|
      dialog = "#dlg-delete-#{kind}"
      draft = "Unsaved #{kind} name"
      visit path
      assert_selector '#removal[data-dialog-ready="true"]'
      fill_in field, with: draft
      click_button trigger, exact: true
      within("#{dialog}[open]") do
        assert_select "Move everything to", selected: "Choose a category"
        save_screenshot("plan-removal-gate-#{kind}-blank.png") if ENV["REMOVAL_GATE_PROOF"]
        assert_button "Delete #{kind} and move everything", disabled: true
        assert_selector "#removal_replacement_id:required:invalid"
        select "Receiving group: Destination", from: "Move everything to"
        assert_button "Delete #{kind} and move everything", disabled: false
        save_screenshot("plan-removal-gate-#{kind}-chosen.png") if ENV["REMOVAL_GATE_PROOF"]
        select "Choose a category", from: "Move everything to"
        assert_button "Delete #{kind} and move everything", disabled: true
        select "Receiving group: Destination", from: "Move everything to"
        save_screenshot("plan-removal-#{kind}-open.png") if ENV["REMOVAL_PROOF"]
        click_button "Cancel", exact: true
      end
      assert_no_selector "#{dialog}[open]"
      assert_current_path path
      assert_selector "#removal button:focus", exact_text: trigger
      assert_field field, with: draft
      assert_equal before, snapshot(plan, group, source, destination, assignment, purchase)
      save_screenshot("plan-removal-#{kind}-cancelled.png") if ENV["REMOVAL_PROOF"]

      click_button trigger, exact: true
      within("#{dialog}[open]") do
        assert_select "Move everything to", selected: "Receiving group: Destination"
        assert_button "Delete #{kind} and move everything", disabled: false
        find("#removal_replacement_id").send_keys(:escape)
      end
      assert_no_selector "#{dialog}[open]"
      assert_selector "#removal button:focus", exact_text: trigger
      assert_field field, with: draft
      assert_equal before, snapshot(plan, group, source, destination, assignment, purchase)

      click_link "Cancel", exact: true
      assert_current_path users_budget_path(plan.public_id)
      visit path
      assert_selector '#removal[data-dialog-ready="true"]'
      assert_field field, with: original_name
      click_button trigger, exact: true
      within("#{dialog}[open]") do
        assert_select "Move everything to", selected: "Choose a category"
        assert_button "Delete #{kind} and move everything", disabled: true
        click_button "Cancel", exact: true
      end
      assert_equal before, snapshot(plan, group, source, destination, assignment, purchase)
    end
  end

  private
    def snapshot(plan, group, source, destination, assignment, purchase)
      [ plan.reload.knowledge, group.reload.attributes, source.reload.attributes,
        destination.reload.attributes, assignment.reload.attributes, purchase.reload.attributes ]
    end
end
