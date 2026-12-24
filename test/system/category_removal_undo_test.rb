require "application_system_test_case"

# #56 November 23 reference vectors. The unrelated target and savings
# account reproduce the recorded starting totals.
class CategoryRemovalUndoTest < ApplicationSystemTestCase
  setup do
    travel_to Time.zone.local(2026, 11, 23, 12)
    @month = Date.current.beginning_of_month
    @plan = PlanLifecycle.create_plan(users(:one), name: "Audit 56")
    @group = @plan.category_groups.create!(name: "TEST Audit")
    @cash = Account.open!(budget: @plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => -278210 })
    Account.open!(budget: @plan, attributes: { "name" => "Savings", "type" => "savings", "balance" => 278210 })
    @loan = @group.categories.create!(name: "Loan payment", budget: @plan)
    @plan.accounts.create!(name: "Loan", type: "studentLoan", interest_rate: 5, minimum_payment: 400000, paired_category_id: @loan.id)
    MonthlyTarget.set_debt!(@loan, 400000, month: @month)
    monthly_category("Existing", 100000)
    visit users_sign_in_path
    fill_in "Email", with: users(:one).email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  def monthly_category(name, amount)
    c = @group.categories.create!(budget: @plan, name: name)
    MonthlyTarget.set!(c, amount, month: @month)
    c
  end

  test "CAT-07 conflicting monthly targets and earlier steps" do
    @source = monthly_category("Source", 25000)
    @destination = monthly_category("Destination", 40000)
    visit users_budget_path(@plan.public_id)
    find("[data-testid='assigned-editor-#{@source.public_id}']").click
    find_field("Assigned for Source").set("10").send_keys(:enter)
    assert_button "Edit assigned for Source: $10.00"
    find(".app-shell-sidebar a", text: "Cash").click
    click_link "Add Transaction"
    assert_selector "[data-controller~=field][data-field-ready=true]"
    fill_in "Memo", with: "Audit56"
    fill_in "Outflow", with: "3"
    select "Source", from: "Category"
    click_button "Save", exact: true
    assert_text "Transaction saved."
    within(".app-shell-sidebar") { click_link "Plan" }
    find("a[aria-label='Edit category Source']").click
    assert_selector '[data-controller="dialog"][data-dialog-ready=true]'
    click_button "Delete Category", exact: true
    select "TEST Audit: Destination", from: "replacement_id"
    click_button "Delete category and move everything"
    assert_text "Everything moved to Destination."
    check_migration(true)
    click_button "Undo"
    assert_text "Undid deleting the category."
    check_migration(false)
    save_screenshot("category_restored.png")
    click_button "Redo"
    assert_text "Redid deleting the category."
    check_migration(true)
    save_screenshot("category_redone.png")
    click_button "Undo"
    assert_text "Undid deleting the category."
    click_button "Undo"
    assert_text "Undid adding the transaction."
    click_button "Undo"
    assert_text "Undid the assigned amount."
    assert_selector ".shell-pill-amount", exact_text: "$0.00"
    assert_equal(-278_210, @cash.reload.balance)
    save_screenshot("category_cleanup.png")
    [ "the assigned amount", "adding the transaction", "deleting the category" ].each do |action|
      click_button "Redo"
      assert_text "Redid #{action}."
    end
    page.refresh
    check_migration(true)
    assert_equal 400_000, @loan.reload.goal_target
  end

  def check_migration(moved)
    assert_equal moved, @source.reload.deleted
    assert_equal [ 25_000, 40_000 ], [ @source.goal_target, @destination.reload.goal_target ]
    owner = moved ? @destination : @source
    assert_equal owner.id, @cash.transactions.not_deleted.find_by!(amount: -3000).category_id
    assert_equal [ 10_000, -3000 ], owner.month_category_for(@month).attributes.values_at("budgeted", "activity")
    assert_equal (moved ? 30_000 : 15_000), MonthlyTarget.remaining(owner, @month)
    assert_selector ".shell-pill-amount", exact_text: "-$10.00"
    assert_equal(-281_210, @cash.reload.balance)
    within("tr.data-table__row", text: owner.name) { assert_selector "td[data-label=Available]", text: "$7.00" }
  end

  test "CAT-07 zero history target restored after immediate deletion" do
    @source = monthly_category("TEST Target Delete", 25000)
    visit users_budget_path(@plan.public_id)
    find("a[aria-label='Edit category TEST Target Delete']").click
    click_button "Delete category"
    assert_text "Category deleted."
    assert_equal 500_000, @plan.categories.not_deleted.sum(:goal_target)
    click_button "Undo"
    assert_text "Undid deleting the category."
    page.refresh
    assert_selector "tr.data-table__row", text: "TEST Target Delete"
    assert_equal 25_000, MonthlyTarget.remaining(@source.reload, @month)
    assert_equal 525_000, @plan.categories.not_deleted.sum(:goal_target)
    save_screenshot("category_zero_restored.png")
  end
end
