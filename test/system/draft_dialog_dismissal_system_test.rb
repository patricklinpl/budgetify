require "application_system_test_case"

# #71 DLG-01/DLG-07: dismiss without saving, return focus, and distinguish
# an in-memory form draft from the saved plan. Synthetic Budgetify data.
class DraftDialogDismissalSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Dismissal proof plan")
    @group = @plan.category_groups.create!(name: "Proof Essentials")
    @category = @group.categories.create!(budget: @plan, name: "Proof Groceries")
    @category.month_category_for(Date.current.beginning_of_month).update!(budgeted: 50_000)
    @cash = Account.open!(budget: @plan, attributes: { "name" => "TEST Cash", "type" => "checking", "balance" => 500_000 })
    @payees = %w[Alpha Beta].map { |n| @plan.payees.create!(name: "Proof #{n}") }
    writer = TransactionWriter.new(@plan)
    @payees.each do |payee|
      writer.persist_new!(writer.build("account_id" => @cash.public_id, "date" => Date.current.iso8601, "amount" => -10_000,
        "payee_id" => payee.public_id, "cleared" => "uncleared"))
    end
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  test "New View retains name and category checks on the same page, but not on a fresh load" do
    visit users_budget_path(@plan.public_id)
    id = "dlg-new-view"
    before = snapshot
    evidence(id, "View Name", "Unsaved Custom View", before, checkbox: "Proof Groceries")
    refresh
    open_modal(id)
    assert_field "View Name", with: ""
    assert_unchecked_field "Proof Groceries"
    assert_equal before, snapshot
    capture("new-view-fresh")
  end

  test "Add Category Group and Add Category retain their typed names only on the same page" do
    visit users_budget_path(@plan.public_id)
    before = snapshot
    [ [ "dlg-add-category-group", "Group Name", "Unsaved Category Group" ],
      [ "dlg-add-category-#{@group.public_id}", "Category Name", "Unsaved Category" ] ].each do |id, label, draft|
      evidence(id, label, draft, before)
      refresh
      open_modal(id)
      assert_field label, with: ""
      assert_equal before, snapshot
      capture(label == "Group Name" ? "add-category-group-fresh" : "add-category-fresh")
      click_button "Cancel", exact: true
    end
  end

  test "Combine Payees retains selected payees and typed name on the same page; reload resets both" do
    visit users_budget_payees_path(@plan.public_id)
    id = "dlg-combine-payees"
    select_payee("Proof Alpha").check
    select_payee("Proof Beta").check
    before = snapshot
    evidence(id, "Combine into", "Unsaved Combined Name", before) do
      assert select_payee("Proof Alpha").checked?
      assert select_payee("Proof Beta").checked?
      assert_text "2 payees selected"
    end
    refresh
    @payees.each { |payee| refute select_payee(payee.name).checked? }
    assert_button "Combine", disabled: true
    select_payee("Proof Alpha").check
    select_payee("Proof Beta").check
    open_modal(id)
    assert_field "Combine into", with: "Proof Alpha"
    assert_equal before, snapshot
    capture("combine-payees-fresh")
  end

  private
    def select_payee(name) = find("input[aria-label='Select #{name}']")

    def evidence(id, label, draft, before, checkbox: nil)
      open_modal(id)
      within("##{id}") do
        assert_field label, focused: true
        fill_in label, with: draft
        check checkbox if checkbox
      end
      click_native_backdrop(id)
      assert_selector "##{id}[open]"
      assert_field label, with: draft
      assert_checked_field checkbox if checkbox
      assert_equal before, snapshot
      within("##{id}") { click_button "Cancel", exact: true }
      verify_dismissal(id, before)
      yield if block_given?
      open_modal(id)
      within("##{id}") do
        assert_field label, with: draft, focused: true
        assert_checked_field checkbox if checkbox
      end
      capture(id.start_with?("dlg-add-category-") && id != "dlg-add-category-group" ? "dlg-add-category-retained" : "#{id}-retained")
      page.send_keys(:escape)
      verify_dismissal(id, before)
      yield if block_given?
      open_modal(id)
      within("##{id}") do
        assert_field label, with: draft, focused: true
        assert_checked_field checkbox if checkbox
        click_button "Cancel", exact: true
      end
      verify_dismissal(id, before)
    end

    def open_modal(id)
      assert_selector "[data-dialog-ready] button[data-dialog-id='#{id}']"
      find("button[data-dialog-id='#{id}']").click
      assert_selector "##{id}[open]"
    end

    def verify_dismissal(id, before)
      assert_no_selector "##{id}[open]"
      assert_selector "button[data-dialog-id='#{id}']:focus"
      assert_equal before, snapshot
    end

    def click_native_backdrop(id)
      r = page.evaluate_script("document.querySelector('dialog[open]').getBoundingClientRect().toJSON()")
      assert_operator r.fetch("left"), :>, 2
      point = [ (r.fetch("left") / 2).floor, (r.fetch("top") + r.fetch("height") / 2).floor ]
      page.execute_script("document.addEventListener('click', e => window.draftProbeClicked = [e.isTrusted, e.target.id], { capture: true, once: true });")
      page.driver.browser.action.move_to_location(*point).click.perform
      assert_equal [ true, id ], page.evaluate_script("window.draftProbeClicked")
    end

    def capture(suffix)
      save_screenshot("draft-dismissal-#{suffix}.png") if ENV["DRAFT_DISMISSAL_PROOF"]
    end

    def snapshot
      views = @plan.saved_views.reload.to_a
      [ @plan.reload.server_knowledge, @user.reload.server_knowledge, @cash.reload.attributes,
       @plan.categories.reorder(:id).map(&:attributes), @plan.category_groups.order(:id).map(&:attributes),
       @category.month_category_for(Date.current.beginning_of_month).reload.attributes,
       @plan.payees.order(:id).map(&:attributes), @plan.transactions.order(:id).map(&:attributes),
       views.map { |view| [ view.attributes, view.saved_view_categories.order(:id).map(&:attributes) ] } ]
    end
end
