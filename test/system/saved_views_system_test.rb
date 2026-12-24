require "application_system_test_case"

# #59 VIEW-01 in a real browser, normal clicks only: open New View, name it, pick
# a category, Save; the grid narrows. Navigate away with View All and back with the
# view link, then reload: the view keeps its category predicate. Cancel saves
# nothing. [engineering] The dialog and the views row are this app's own control.
# Synthetic data.
class SavedViewsSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Views system plan")
    @plan.categories.where(internal: false).update_all(deleted: true)
    @plan.category_groups.where(internal: false).update_all(deleted: true)
    group = @plan.category_groups.create!(name: "Needs")
    group.categories.create!(budget: @plan, name: "Groceries")
    group.categories.create!(budget: @plan, name: "Rent")
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit users_budget_path(@plan.public_id)
  end

  # Stimulus connects after load; clicking before that would skip the dialog controller.
  def wait_for_dialog_controller
    page.document.synchronize do
      raise Capybara::ExpectationNotMet, "dialog not connected" unless page.evaluate_script(
        "!!window.Stimulus && !!window.Stimulus.getControllerForElementAndIdentifier(document.querySelector('.budget-views'), 'dialog')"
      )
    end
  end

  def rows = all("tr.data-table__row .budget-grid__label", visible: true).map(&:text).sort

  # Retries until the listed rows match, so a Turbo visit in flight cannot be read half done.
  def assert_rows(expected)
    page.document.synchronize { raise Capybara::ExpectationNotMet, "rows #{rows.inspect}" unless rows == expected }
  end

  test "Cancel saves nothing; Save narrows the grid; the view survives navigating away, back and reload" do
    assert_rows %w[Groceries Rent]
    wait_for_dialog_controller

    click_button "New View…"
    within("dialog#dlg-new-view") do
      fill_in "View Name", with: "Food"
      check "Groceries"
      click_button "Cancel"
    end
    assert_no_selector "dialog#dlg-new-view[open]"
    assert_equal 0, @plan.saved_views.count

    click_button "New View…"
    within("dialog#dlg-new-view") do
      fill_in "View Name", with: "Food"
      check "Groceries"
      click_button "Save"
    end
    assert_text "View \"Food\" saved."
    assert_rows %w[Groceries]

    within("nav[aria-label='Saved views']") { click_link "View All" }
    assert_rows %w[Groceries Rent]
    click_link "Food"
    assert_rows %w[Groceries]

    visit current_url
    assert_rows %w[Groceries]
  end

  # fixtures/undocumented/views/saved_view/activate_view.json
  # December 14 saved_view/create_view_groceries_vacation and edit_rename_and_select_categories.
  test "a new view with no checks shows All until categories are selected in Edit View" do
    wants = @plan.category_groups.create!(name: "Wants")
    wants.categories.create!(budget: @plan, name: "Vacation")
    rent = @plan.categories.find_by!(name: "Rent", deleted: false)
    month = Date.current.beginning_of_month
    MonthAssignment.set!(budget: @plan, category: rent, month: month, amount: 12_340, user: @user)
    visit users_budget_path(@plan.public_id)
    assert_rows %w[Groceries Rent Vacation]
    wait_for_dialog_controller
    click_button "New View…"
    within("#dlg-new-view") do
      fill_in "View Name", with: "AUD View A"
      click_button "Cancel"
    end
    assert_no_selector "#dlg-new-view[open]"
    assert_empty @plan.saved_views.reload

    click_button "New View…"
    within("#dlg-new-view") do
      fill_in "View Name", with: "AUD View A"
      click_button "Save"
    end
    assert_selector "nav a[aria-current=true]", text: "AUD View A"
    view = @plan.saved_views.reload.sole
    assert_empty view.category_ids
    page.refresh
    assert_current_path users_budget_path(@plan.public_id, view: view.public_id)
    assert_selector "nav a[aria-current=true]", text: "AUD View A"
    assert_rows %w[Groceries Rent Vacation]
    assert_no_selector "[data-view-notice]"
    assert_selector "tr.data-table__row", text: /Rent.*\$12\.34/m

    wait_for_dialog_controller
    click_button "Manage Views"
    within("#dlg-manage-views") do
      find("summary", text: "Edit View").click
      assert_selector "input[type=checkbox]:not(:checked)", count: 3
      fill_in "View Name", with: "AUD View B"
      check "Groceries"
      check "Vacation"
      click_button "Save"
    end
    assert_selector "nav a[aria-current=true]", text: "AUD View B"
    page.refresh
    assert_current_path users_budget_path(@plan.public_id, view: view.public_id)
    assert_rows %w[Groceries Vacation]
    assert_equal "AUD View B", view.reload.name
    assert_equal %w[Groceries Vacation], view.categories.order(:name).pluck(:name)
    within("[data-view-notice]") { click_link "View All" }
    assert_rows %w[Groceries Rent Vacation]
    assert_selector "tr.data-table__row", text: /Rent.*\$12\.34/m
    assert_equal 12_340, rent.month_category_for(month).reload.budgeted
  end

  test "clicking the active saved view returns to All without changing the month, amounts or membership" do
    groceries = @plan.categories.find_by!(name: "Groceries", deleted: false)
    rent = @plan.categories.find_by!(name: "Rent", deleted: false)
    month = Date.current.beginning_of_month
    MonthAssignment.set!(budget: @plan, category: rent, month: month, amount: 12_340, user: @user)
    view = @plan.saved_views.create!(name: "Food", categories: [ groceries ])
    balances = -> { MonthCategory.where(category: [ groceries, rent ]).order(:id).pluck(:category_id, :month, :budgeted, :activity) }
    amounts = balances.call
    visit users_budget_path(@plan.public_id)
    assert_rows %w[Groceries Rent]

    click_link "Food"
    assert_rows %w[Groceries]
    assert_selector "nav[aria-label='Saved views'] a[aria-current=true]", text: "Food"
    click_link "Food"
    assert_current_path users_budget_path(@plan.public_id)
    assert_rows %w[Groceries Rent]
    page.refresh
    assert_rows %w[Groceries Rent]
    assert_no_selector "nav[aria-label='Saved views'] a[aria-current=true], [data-view-notice]"
    assert_selector ".budget-grid[aria-label='Budget for #{month.strftime("%B %Y")}']"
    assert_selector "tr.data-table__row", text: /Rent.*\$12\.34/m
    assert_equal [ groceries.id ], view.reload.category_ids
    assert_equal amounts, balances.call
  end

  test "Manage Views: rename and reselect, an inline Cancel keeps the view, Delete removes it and leaves the categories, Done closes" do
    view = @plan.saved_views.create!(name: "Food")
    view.saved_view_categories.create!(category: @plan.categories.find_by!(name: "Groceries"))
    visit users_budget_path(@plan.public_id)
    wait_for_dialog_controller

    click_button "Manage Views"
    within("dialog#dlg-manage-views") do
      find("summary", text: "Edit View").click
      fill_in "View Name", with: "Home"
      uncheck "Groceries"
      check "Rent"
      click_button "Save"
    end
    assert_text "View \"Home\" updated."
    assert_rows %w[Rent]
    assert_equal [ "Home", [ "Rent" ] ], [ view.reload.name, view.categories.pluck(:name) ]

    wait_for_dialog_controller
    click_button "Manage Views"
    within("dialog#dlg-manage-views") do
      find("summary", text: "Delete").click
      assert_text "Delete the Home view?"
      click_button "Cancel"
      assert_no_text "Delete the Home view?"
      assert_equal 1, @plan.saved_views.count
      find("summary", text: "Delete").click
      click_button "Delete", exact: true
    end
    assert_text "View \"Home\" deleted."
    assert_equal 0, @plan.saved_views.count
    assert_rows %w[Groceries Rent]
    assert_equal 2, @plan.categories.not_deleted.where(name: %w[Groceries Rent]).count
    # [reference] YNAB keeps Manage Views open after a delete.
    assert_selector "dialog#dlg-manage-views[open]"
    assert_no_selector "[data-view-row]"
    assert_selector "[data-built-in-view]", count: 4
  end

  test "DLG-03 and DLG-07 Manage Views dismissal preserves the active view and saves nothing" do
    groceries = @plan.categories.not_deleted.find_by!(name: "Groceries")
    assignment = groceries.month_category_for(Date.current.beginning_of_month)
    assignment.update!(budgeted: 20_000)
    view = @plan.saved_views.create!(name: "Food")
    view.saved_view_categories.create!(category: groceries)
    snapshot = -> { [ view.reload.attributes, view.saved_view_categories.order(:id).map(&:attributes),
      groceries.reload.attributes, assignment.reload.attributes, @plan.reload.knowledge ] }
    before = snapshot.call
    visit users_budget_path(@plan.public_id)
    click_link "Food"
    assert_rows %w[Groceries]
    active_url = current_url
    wait_for_dialog_controller
    click_button "Manage Views"
    assert_selector "#dlg-manage-views[open]"
    row = "[data-view-row='#{view.public_id}']"

    within(row) do
      find("summary", text: "Edit View").click
      fill_in "View Name", with: "Unsaved view name"
      check "Rent"
      find("summary", exact_text: "Delete").click
      assert_text "Delete the Food view?"
      save_screenshot("manage-views-cancel-open.png") if ENV["VIEWS_CANCEL_PROOF"]
      click_button "Cancel", exact: true
      assert_no_text "Delete the Food view?"
      assert_selector "summary:focus", exact_text: "Delete"
      assert_field "View Name", with: "Unsaved view name"
      assert_checked_field "Rent"
      save_screenshot("manage-views-cancel-inline.png") if ENV["VIEWS_CANCEL_PROOF"]
    end
    assert_selector "#dlg-manage-views[open]"
    assert_equal before, snapshot.call

    within(row) { find("summary", exact_text: "Delete").click }
    within("#dlg-manage-views") { click_button "Done" }
    assert_no_selector "#dlg-manage-views[open]"
    assert_selector "button[data-dialog-id=dlg-manage-views]:focus"
    assert_current_path active_url, url: true
    assert_rows %w[Groceries]
    assert_equal before, snapshot.call

    click_button "Manage Views"
    within(row) do
      assert_text "Delete the Food view?"
      assert_field "View Name", with: "Unsaved view name"
      find_button("Cancel", exact: true).send_keys(:escape)
    end
    assert_no_selector "#dlg-manage-views[open]"
    assert_selector "button[data-dialog-id=dlg-manage-views]:focus"
    assert_equal before, snapshot.call

    click_button "Manage Views"
    within(row) do
      assert_text "Delete the Food view?"
      assert_field "View Name", with: "Unsaved view name"
    end

    visit active_url
    wait_for_dialog_controller
    click_button "Manage Views"
    within(row) do
      assert_no_text "Delete the Food view?"
      find("summary", text: "Edit View").click
      assert_field "View Name", with: "Food"
      assert_unchecked_field "Rent"
    end
    assert_equal before, snapshot.call
  end

  test "Manage Views lists the built-in views even with no custom view, with no edit or delete" do
    visit users_budget_path(@plan.public_id)
    wait_for_dialog_controller
    assert_no_button "Edit View"
    click_button "Manage Views"
    within("dialog#dlg-manage-views") do
      assert_equal [ "Underfunded", "Overfunded", "Money Available", "Snoozed" ], all("[data-built-in-view]").map { |n| n["data-built-in-view"] }
      assert_no_text "Overspent"
      assert_no_selector "summary"
    end
  end

  test "the toolbar Edit View button opens the active view's editor" do
    view = @plan.saved_views.create!(name: "Food")
    view.saved_view_categories.create!(category: @plan.categories.find_by!(name: "Groceries"))
    visit users_budget_path(@plan.public_id, view: view.public_id)
    wait_for_dialog_controller
    click_button "Edit View"
    within("dialog#dlg-manage-views") do
      assert_selector "details[open] input[name='saved_view[name]'][value='Food']"
    end
  end

  test "Manage Views: Move up reorders a built-in row, Manage Views reopens, and the order survives a reload and shapes the chips" do
    visit users_budget_path(@plan.public_id)
    wait_for_dialog_controller
    click_button "Manage Views"
    within("dialog#dlg-manage-views") { click_button "Move up", match: :first }
    keys = -> { all("dialog#dlg-manage-views[open] [data-view-key]").map { |n| n["data-view-key"] } }
    # The first row has no Move up, so the first Move up button belongs to the second row.
    wait_for_keys = lambda do |expected|
      page.document.synchronize { raise Capybara::ExpectationNotMet, keys.call.inspect unless keys.call == expected }
    end
    wait_for_keys.call(%w[overfunded underfunded money_available snoozed])
    page.save_screenshot("/tmp/views_reorder.png") if ENV["SAVE_PROOF"]
    visit users_budget_path(@plan.public_id)
    preset_chips = all("ul[aria-label=Filters] .shell-chip", minimum: 5).map(&:text).reject { |label| label == "All" || label.end_with?("Overspent") }
    assert_equal %w[Overfunded Underfunded Money\ Available Snoozed], preset_chips
    wait_for_dialog_controller
    click_button "Manage Views"
    wait_for_keys.call(%w[overfunded underfunded money_available snoozed])
  end
end
