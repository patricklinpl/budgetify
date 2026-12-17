require "application_system_test_case"

class CategoryLifecycleSystemTest < ApplicationSystemTestCase
  # #56 CAT-02..CAT-04 [reference]: rename/hide/unhide and category deletion
  # through the running app, against the sanitized reference cases captured
  # 2026-12-14 (fixtures/undocumented/categories). Budgetify's surface is the
  # category edit page and the plan's hidden-categories toggle rather than the
  # reference's popup [engineering]; the verified behaviors are the reference's.
  def open_delete_dialog
    assert_selector '[data-controller="dialog"][data-dialog-ready=true]'
    click_button "Delete Category", exact: true
    assert_selector "#dlg-delete-category[open]"
  end

  def sign_in_and_open(plan, user)
    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit users_budget_path(plan.public_id)
  end

  test "CAT-02 rename, validation, cancel, hide and unhide keep the values" do
    travel_to Time.zone.local(2026, 12, 15, 12) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Lifecycle audit")
      account = Account.open!(budget: plan, attributes: { "name" => "Everyday Checking", "type" => "checking", "balance" => 1_000_000 })
      group = plan.category_groups.not_deleted.where(internal: false).first
      category = group.categories.create!(budget: plan, name: "AUD Cat A")
      sibling = group.categories.create!(budget: plan, name: "AUD Cat B")
      writer = TransactionWriter.new(plan)
      writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601,
        "payee_name" => "AUD Grocer", "amount" => -200_000, "category_id" => category.public_id,
        "cleared" => "uncleared", "approved" => true))
      category.month_category_for(Date.current.beginning_of_month).update!(budgeted: 200_000)

      sign_in_and_open(plan, user)
      within("tr.data-table__row", text: "AUD Cat A") do
        assert_button "Edit assigned for AUD Cat A: $200.00", exact: true
        assert_selector "td[data-label=Activity]", exact_text: "-$200.00"
        assert_selector "td[data-label=Available]", text: "$0.00"
      end

      # Rename keeps the row's position and values; the name shows after save.
      first_position = all("tr.data-table__row").find_index { |row| row.text.include?("AUD Cat A") }
      find("a[aria-label='Edit category AUD Cat A']").click
      fill_in "Category name", with: "AUD Cat A2"
      click_button "Save category"
      assert_text "Category saved."
      rows = all("tr.data-table__row").map(&:text)
      assert_equal first_position, rows.find_index { |text| text.include?("AUD Cat A2") }
      within("tr.data-table__row", text: "AUD Cat A2") do
        assert_button "Edit assigned for AUD Cat A2: $200.00", exact: true
        assert_selector "td[data-label=Activity]", exact_text: "-$200.00"
        assert_selector "td[data-label=Available]", text: "$0.00"
      end

      # Reference validation, verbatim [reference].
      find("a[aria-label='Edit category AUD Cat A2']").click
      fill_in "Category name", with: "AUD Cat B"
      click_button "Save category"
      assert_text "A category with this name already exists in this group"
      fill_in "Category name", with: ""
      click_button "Save category"
      assert_text "The category name is required."
      click_link "Cancel"
      assert_no_text "Category saved."
      assert_equal "AUD Cat A2", category.reload.name
      assert_equal "AUD Cat B", sibling.reload.name

      find("a[aria-label='Edit category AUD Cat A2']").click
      fill_in "Category name", with: "AUD Discarded"
      click_link "Cancel"
      assert_selector "tr.data-table__row", text: "AUD Cat A2"
      assert_no_selector "tr.data-table__row", text: "AUD Discarded"
      assert_equal "AUD Cat A2", category.reload.name

      # Hide: the row leaves the grid, the group totals drop, RTA is
      # unchanged, and the hidden listing shows the same values [reference].
      assert_selector ".shell-pill-amount", exact_text: "$800.00"
      find("a[aria-label='Edit category AUD Cat A2']").click
      select "Hidden", from: "Visibility"
      click_button "Save category"
      assert_text "Category saved."
      assert_no_selector "tr.data-table__row", text: "AUD Cat A2"
      within("tr.data-table__group", text: group.name) do
        assert_selector "td[data-label=Assigned]", exact_text: "$0.00"
        assert_selector "td[data-label=Activity]", exact_text: "$0.00"
        assert_selector "td[data-label=Available]", exact_text: "$0.00"
      end
      assert_selector ".shell-pill-amount", exact_text: "$800.00"
      click_link "Show 1 hidden category", exact: true
      within("tr.data-table__row", text: "AUD Cat A2 (hidden)") do
        assert_button "Edit assigned for AUD Cat A2: $200.00", exact: true
        assert_selector "td[data-label=Activity]", exact_text: "-$200.00"
        assert_selector "td[data-label=Available]", text: "$0.00"
      end

      save_screenshot("cat02_hidden_rows.png")

      # Unhide restores the row at its previous position [reference].
      find("a[aria-label='Edit category AUD Cat A2']").click
      select "Shown in the budget", from: "Visibility"
      click_button "Save category"
      assert_text "Category saved."
      assert_no_link "Show 1 hidden category", exact: true
      rows = all("tr.data-table__row").map(&:text)
      assert_equal first_position, rows.find_index { |text| text.include?("AUD Cat A2") }
      within("tr.data-table__row", text: "AUD Cat A2") do
        assert_button "Edit assigned for AUD Cat A2: $200.00", exact: true
        assert_selector "td[data-label=Activity]", exact_text: "-$200.00"
        assert_selector "td[data-label=Available]", text: "$0.00"
      end

      # Reload keeps everything.
      visit users_budget_path(plan.public_id)
      within("tr.data-table__row", text: "AUD Cat A2") do
        assert_button "Edit assigned for AUD Cat A2: $200.00", exact: true
        assert_selector "td[data-label=Activity]", exact_text: "-$200.00"
        assert_selector "td[data-label=Available]", text: "$0.00"
      end
      assert_selector ".shell-pill-amount", exact_text: "$800.00"
    end
  end

  test "CAT-03 an empty category deletes from the edit page with no prompt" do
    travel_to Time.zone.local(2026, 12, 15, 12) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Delete empty audit")
      Account.open!(budget: plan, attributes: { "name" => "Everyday Checking", "type" => "checking", "balance" => 1_000_000 })
      group = plan.category_groups.not_deleted.where(internal: false).first
      category = group.categories.create!(budget: plan, name: "AUD Cat C")

      sign_in_and_open(plan, user)
      find("a[aria-label='Edit category AUD Cat C']").click
      assert_text "This category has no transactions or assigned money. It is deleted at once."
      click_button "Delete category"
      assert_text "Category deleted."
      assert_no_selector "tr.data-table__row", text: "AUD Cat C"
      assert category.reload.deleted
      visit users_budget_path(plan.public_id)
      assert_no_selector "tr.data-table__row", text: "AUD Cat C"
      save_screenshot("cat03_empty_category_deleted.png")
    end
  end

  test "CAT-04 a future-month assignment alone is confirmed and returned, not migrated" do
    user = users(:one)
    plan = PlanLifecycle.create_plan(user, name: "Delete impact audit")
    group = plan.category_groups.not_deleted.where(internal: false).first
    source = group.categories.create!(budget: plan, name: "AUD Future")
    current_month = Date.current.beginning_of_month
    next_month = current_month.next_month
    source.month_category_for(next_month).update!(budgeted: 25_000)

    sign_in_and_open(plan, user)
    visit users_budget_path(plan.public_id, month: next_month.strftime("%Y-%m"))
    assert_selector "[data-snapshot-category='#{source.public_id}'] [data-label=Available]", exact_text: "$25.00"
    assert_no_selector "a[aria-label='Edit category AUD Future']"
    visit edit_users_budget_category_path(plan.public_id, source.public_id, month: next_month.strftime("%Y-%m"))
    # [engineering] A future-month assignment alone is assigned money: it asks
    # to be confirmed and returns to Ready to Assign, with no replacement.
    assert_text "$25.00 is assigned and will return to Ready to Assign."
    open_delete_dialog
    assert_text "Total returned: $25.00"
    assert_no_selector "#removal_replacement_id"
  end

  test "CAT-04 delete impact separates future assignment from this month's available amount" do
    user = users(:one)
    plan = PlanLifecycle.create_plan(user, name: "Delete impact available")
    Account.open!(budget: plan, attributes: { "name" => "Everyday Checking", "type" => "checking", "balance" => 1_000_000 })
    group = plan.category_groups.not_deleted.where(internal: false).first
    source = group.categories.create!(budget: plan, name: "AUD Future")
    group.categories.create!(budget: plan, name: "AUD Keep")
    current_month = Date.current.beginning_of_month
    MonthAssignment.set!(budget: plan, category: source, month: current_month, amount: 3_000, user: user)
    MonthAssignment.set!(budget: plan, category: source, month: current_month.next_month, amount: 25_000, user: user)
    writer = TransactionWriter.new(plan)
    writer.persist_new!(writer.build("account_id" => plan.accounts.first.public_id, "date" => Date.current.iso8601,
      "payee_name" => "AUD Shop", "amount" => -1_000, "category_id" => source.public_id, "cleared" => "uncleared", "approved" => true))

    sign_in_and_open(plan, user)
    visit edit_users_budget_category_path(plan.public_id, source.public_id)
    open_delete_dialog
    within("#dlg-delete-category") do
      assert_text "$28.00 assigned in all months"
      assert_text "$2.00 available in #{current_month.strftime('%B %Y')}"
      assert_no_text "$27.00"
    end
  end

  test "CAT-04 card vector: two card transactions, migration keeps both payment availabilities" do
    travel_to Time.zone.local(2026, 12, 15, 12) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Delete card audit")
      Account.open!(budget: plan, attributes: { "name" => "Everyday Checking", "type" => "checking", "balance" => 1_000_000 })
      visa = Account.open!(budget: plan, attributes: { "name" => "AUD Visa", "type" => "creditCard", "balance" => 0 })
      mastercard = Account.open!(budget: plan, attributes: { "name" => "AUD Mastercard", "type" => "creditCard", "balance" => 0 })
      group = plan.category_groups.not_deleted.where(internal: false).first
      source = group.categories.create!(budget: plan, name: "AUD Cat A2")
      destination = group.categories.create!(budget: plan, name: "AUD Cat Z")
      writer = TransactionWriter.new(plan)
      first = writer.persist_new!(writer.build("account_id" => visa.public_id, "date" => Date.current.iso8601,
        "payee_name" => "AUD Shop", "amount" => -100_000, "category_id" => source.public_id,
        "cleared" => "uncleared", "approved" => true))
      second = writer.persist_new!(writer.build("account_id" => mastercard.public_id, "date" => Date.current.iso8601,
        "payee_name" => "AUD Shop", "amount" => -100_000, "category_id" => source.public_id,
        "cleared" => "uncleared", "approved" => true))
      source.month_category_for(Date.current.beginning_of_month).update!(budgeted: 200_000)

      sign_in_and_open(plan, user)
      # #56 CAT-04 issue vector [reference]: 200 assigned, 0 remaining, and
      # both card-payment availabilities at 100.
      within("tr.data-table__row", text: "AUD Cat A2") do
        assert_button "Edit assigned for AUD Cat A2: $200.00", exact: true
        assert_selector "td[data-label=Available]", text: "$0.00"
      end
      assert_selector ".shell-pill-amount", exact_text: "$800.00"
      %w[Visa Mastercard].each do |card|
        within("tr.data-table__row", text: "AUD #{card}") do
          assert_selector "td[data-label=Available]", text: "$100.00"
        end
      end

      # The delete section lists the impact. Budgetify enforces the required
      # replacement on submit instead of disabling Delete in a modal.
      find("a[aria-label='Edit category AUD Cat A2']").click
      assert_text "2 transaction lines"
      assert_text "$200.00 assigned in total"
      open_delete_dialog
      assert_text "$0.00 available"
      save_screenshot("cat04_delete_impact.png")
      click_button "Delete category and move everything"
      assert_selector "#removal_replacement_id:invalid" # the browser refuses a submit with no choice
      visit users_budget_path(plan.public_id)
      within("tr.data-table__row", text: "AUD Cat A2") do
        assert_button "Edit assigned for AUD Cat A2: $200.00", exact: true
        assert_selector "td[data-label=Available]", text: "$0.00"
      end
      %w[Visa Mastercard].each do |card|
        within("tr.data-table__row", text: "AUD #{card}") do
          assert_selector "td[data-label=Available]", text: "$100.00"
        end
      end

      # Back out using the edit page's Cancel link, not a delete modal.
      # Verify the unchanged state after a fresh visit.
      find("a[aria-label='Edit category AUD Cat A2']").click
      open_delete_dialog
      select "#{group.name}: AUD Cat Z", from: "replacement_id"
      transaction_states = [ first.reload.attributes, second.reload.attributes ]
      send_keys(:escape)
      assert_no_selector "dialog[open]"
      click_link "Cancel"
      assert_current_path users_budget_path(plan.public_id)
      visit users_budget_path(plan.public_id)
      assert_no_text "Category deleted."
      within("tr.data-table__row", text: "AUD Cat A2") do
        assert_button "Edit assigned for AUD Cat A2: $200.00", exact: true
        assert_selector "td[data-label=Activity]", exact_text: "-$200.00"
        assert_selector "td[data-label=Available]", text: "$0.00"
      end
      assert_not source.reload.deleted
      assert_equal transaction_states, [ first.reload.attributes, second.reload.attributes ]
      assert_selector ".shell-pill-amount", exact_text: "$800.00"
      %w[Visa Mastercard].each do |card|
        within("tr.data-table__row", text: "AUD #{card}") do
          assert_selector "td[data-label=Available]", text: "$100.00"
        end
      end

      # Migrate to the zero destination.
      find("a[aria-label='Edit category AUD Cat A2']").click
      open_delete_dialog
      select "#{group.name}: AUD Cat Z", from: "replacement_id"
      click_button "Delete category and move everything"
      assert_text "Category deleted."
      assert_no_selector "tr.data-table__row", text: "AUD Cat A2"
      within("tr.data-table__row", text: "AUD Cat Z") do
        assert_button "Edit assigned for AUD Cat Z: $200.00", exact: true
        assert_selector "td[data-label=Activity]", exact_text: "-$200.00"
        assert_selector "td[data-label=Available]", text: "$0.00"
      end
      assert_equal destination.id, first.reload.category_id
      assert_equal destination.id, second.reload.category_id
      # Both card-payment availabilities remain 100 and Ready to Assign does
      # not move [reference].
      assert_selector ".shell-pill-amount", exact_text: "$800.00"
      %w[Visa Mastercard].each do |card|
        within("tr.data-table__row", text: "AUD #{card}") do
          assert_selector "td[data-label=Available]", text: "$100.00"
        end
      end

      save_screenshot("cat04_card_migration.png")

      visit users_budget_path(plan.public_id)
      within("tr.data-table__row", text: "AUD Cat Z") do
        assert_button "Edit assigned for AUD Cat Z: $200.00", exact: true
        assert_selector "td[data-label=Available]", text: "$0.00"
      end
    end
  end

  test "CAT-04 deleting a category with history needs a replacement and migrates everything" do
    travel_to Time.zone.local(2026, 12, 15, 12) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Delete migrate audit")
      account = Account.open!(budget: plan, attributes: { "name" => "Everyday Checking", "type" => "checking", "balance" => 1_000_000 })
      group = plan.category_groups.not_deleted.where(internal: false).first
      source = group.categories.create!(budget: plan, name: "AUD Cat A2")
      destination = group.categories.create!(budget: plan, name: "AUD Cat B")
      writer = TransactionWriter.new(plan)
      purchase = writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601,
        "payee_name" => "AUD Grocer", "amount" => -5_000, "category_id" => source.public_id,
        "cleared" => "uncleared", "approved" => true))
      source.month_category_for(Date.current.beginning_of_month).update!(budgeted: 10_000)

      sign_in_and_open(plan, user)
      assert_selector ".shell-pill-amount", exact_text: "$990.00"

      # Without a replacement the delete is refused and the source is intact
      # [reference cancel: the source keeps $10.00 / -$5.00 / $5.00].
      find("a[aria-label='Edit category AUD Cat A2']").click
      assert_text "1 transaction line"
      open_delete_dialog
      assert_text "$5.00 available"
      click_button "Delete category and move everything"
      assert_selector "#removal_replacement_id:invalid"
      send_keys(:escape)
      visit users_budget_path(plan.public_id)
      within("tr.data-table__row", text: "AUD Cat A2") do
        assert_button "Edit assigned for AUD Cat A2: $10.00", exact: true
        assert_selector "td[data-label=Activity]", exact_text: "-$5.00"
        assert_selector "td[data-label=Available]", text: "$5.00"
      end

      # With a replacement, everything moves [reference with_history].
      find("a[aria-label='Edit category AUD Cat A2']").click
      open_delete_dialog
      select "#{group.name}: AUD Cat B", from: "replacement_id"
      click_button "Delete category and move everything"
      assert_text "Category deleted."
      assert_no_selector "tr.data-table__row", text: "AUD Cat A2"
      within("tr.data-table__row", text: "AUD Cat B") do
        assert_button "Edit assigned for AUD Cat B: $10.00", exact: true
        assert_selector "td[data-label=Activity]", exact_text: "-$5.00"
        assert_selector "td[data-label=Available]", text: "$5.00"
      end
      assert_selector ".shell-pill-amount", exact_text: "$990.00"
      assert_equal destination.id, purchase.reload.category_id

      # Reload keeps the migration.
      visit users_budget_path(plan.public_id)
      within("tr.data-table__row", text: "AUD Cat B") do
        assert_button "Edit assigned for AUD Cat B: $10.00", exact: true
        assert_selector "td[data-label=Activity]", exact_text: "-$5.00"
        assert_selector "td[data-label=Available]", text: "$5.00"
      end
      assert_selector ".shell-pill-amount", exact_text: "$990.00"
    end
  end
end
