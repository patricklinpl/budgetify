require "application_system_test_case"

# #60 TX-01 [reference, captured 2026-12-15]: picking an existing payee in Add
# Transaction fills Category with that payee's last-used category; nothing is
# saved until Save. Fixture transactions/payee/autofill_existing_payee.json.
class TransactionPayeeAutofillSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Autofill plan")
    @checking = @plan.accounts.create!(name: "Checking", type: "checking", balance: 500_000)
    @savings = @plan.accounts.create!(name: "Savings", type: "savings", balance: 0)
    group = @plan.category_groups.create!(name: "Everyday")
    @groceries = group.categories.create!(budget: @plan, name: "Groceries fixture")
    @dining = group.categories.create!(budget: @plan, name: "Dining fixture")
    @writer = TransactionWriter.new(@plan)
    # Cafe: one past row, Groceries, on this account (the captured shape).
    post_row account: @checking, payee: "Cafe", category: @groceries, amount: -12_000
    # Mixed: Groceries on this account, then a newer Dining out row on Savings,
    # so account-scoped and plan-wide last categories disagree.
    post_row account: @checking, payee: "Mixed", category: @groceries, amount: -3_000
    post_row account: @savings, payee: "Mixed", category: @dining, amount: -4_000
    # Plain: a past row with no category at all.
    post_row account: @checking, payee: "Plain", category: nil, amount: -2_000
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  test "picking an existing payee fills its last-used category; Cancel saves nothing" do
    visit new_form
    assert_selector "[data-field-ready=true]", minimum: 2
    baseline = snapshot
    fill_in "Payee", with: "Cafe"
    find_field("Payee").send_keys(:tab)
    assert_selector "#transaction_payee_options option[value=Cafe]", visible: :all
    assert_select "Category", selected: "Groceries fixture"
    assert_equal baseline, snapshot
    click_link "Cancel"
    assert_current_path users_budget_account_transactions_path(@plan.public_id, @checking.public_id)
    assert_equal baseline, snapshot
  end

  test "the filled category is saved with the row exactly once" do
    visit new_form
    assert_selector "[data-field-ready=true]", minimum: 2
    fill_in "Payee", with: "Cafe"
    find_field("Payee").send_keys(:tab)
    fill_in "Outflow", with: "5"
    assert_difference -> { @plan.transactions.count }, 1 do
      click_button "Save", exact: true
      assert_text "Transaction saved."
    end
    row = @plan.transactions.not_deleted.where(payee: @plan.payees.find_by!(name: "Cafe")).order(:id).last
    assert_equal @groceries.id, row.category_id
    assert_equal(-5_000, row.amount)
  end

  test "a manually chosen category is never overridden" do
    visit new_form
    assert_selector "[data-field-ready=true]", minimum: 2
    select "Dining fixture", from: "Category"
    fill_in "Payee", with: "Cafe"
    find_field("Payee").send_keys(:tab)
    assert_equal @dining.public_id, find_field("Category").value
  end

  test "conflicting account and plan history leaves Category unfilled" do
    visit new_form
    assert_selector "[data-field-ready=true]", minimum: 2
    fill_in "Payee", with: "Mixed"
    find_field("Payee").send_keys(:tab)
    assert_equal "", find_field("Category").value
  end

  test "a payee with no categorized history and a brand-new name both fill nothing" do
    visit new_form
    assert_selector "[data-field-ready=true]", minimum: 2
    fill_in "Payee", with: "Plain"
    find_field("Payee").send_keys(:tab)
    assert_equal "", find_field("Category").value
    fill_in "Payee", with: "Brand New Store"
    find_field("Payee").send_keys(:tab)
    assert_equal "", find_field("Category").value
  end

  test "a transfer payee still replaces and disables Category instead of filling it" do
    visit new_form
    assert_selector "[data-field-ready=true]", minimum: 2
    fill_in "Payee", with: "To/From Savings"
    find_field("Payee").send_keys(:tab)
    assert_field "Category", disabled: true
  end

  test "changing the payee clears its automatic category but does not erase a manual pick" do
    visit new_form
    assert_selector "[data-field-ready=true]", minimum: 2
    fill_in "Payee", with: "Cafe"
    find_field("Payee").send_keys(:tab)
    assert_select "Category", selected: "Groceries fixture"

    fill_in "Payee", with: "To/From Savings"
    assert_select "Category", selected: "Category not needed", disabled: true
    fill_in "Payee", with: "Mixed"
    find_field("Payee").send_keys(:tab)
    assert_select "Category", selected: "No category"

    select "Dining fixture", from: "Category"
    select "No category", from: "Category"
    fill_in "Payee", with: "Cafe"
    find_field("Payee").send_keys(:tab)
    assert_select "Category", selected: "No category"
  end

  test "a failed Save retains suggestion provenance so changing to an ambiguous payee cannot save a stale category" do
    visit new_form
    assert_selector "[data-field-ready=true]", minimum: 2
    baseline = snapshot
    fill_in "Payee", with: "Cafe"
    find_field("Payee").send_keys(:tab)
    assert_select "Category", selected: "Groceries fixture"
    reject_two_amounts
    assert_select "Category", selected: "Groceries fixture"
    assert_equal baseline, snapshot

    fill_in "Payee", with: "Mixed"
    find_field("Payee").send_keys(:tab)
    assert_select "Category", selected: "No category"
    find_field("Inflow").send_keys([ :control, "a" ], :backspace, :tab)
    assert_field "Inflow", with: ""
    assert_difference -> { @plan.transactions.count }, 1 do
      click_button "Save", exact: true
      assert_text "Transaction saved."
    end
    row = @checking.transactions.order(:id).last
    assert_equal "Mixed", row.payee.name
    assert_nil row.category_id
    assert_equal(-5_000, row.amount)
  end

  test "after a failed Save, a manual category and an explicit clear both survive a payee change" do
    [ "Dining fixture", "No category" ].each do |choice|
      visit new_form
      assert_selector "[data-field-ready=true]", minimum: 2
      select "Dining fixture", from: "Category"
      select "No category", from: "Category" if choice == "No category"
      fill_in "Payee", with: "Mixed"
      reject_two_amounts
      fill_in "Payee", with: "Cafe"
      find_field("Payee").send_keys(:tab)
      assert_select "Category", selected: choice
    end
  end

  test "manual suggestions can be disabled per payee, persist on reload, and can be restored" do
    cafe = @plan.payees.find_by!(name: "Cafe")
    before = [ @plan.transactions.count, @checking.reload.balance ]
    visit users_budget_payees_path(@plan.public_id)
    within("#payee-#{cafe.public_id}") do
      find("summary", text: "Category suggestions for manual transactions: On").click
      click_button "Do not auto-categorize"
    end
    assert_text "Category suggestions for new manual transactions are off for Cafe."
    visit users_budget_payees_path(@plan.public_id)
    within("#payee-#{cafe.public_id}") { assert_text "Category suggestions for manual transactions: Off" }
    assert_equal before, [ @plan.transactions.count, @checking.reload.balance ]

    visit new_form
    assert_selector "[data-field-ready=true]", minimum: 2
    assert_selector "#transaction_payee_options option[value=Cafe]", visible: :all
    fill_in "Payee", with: "Cafe"
    find_field("Payee").send_keys(:tab)
    assert_select "Category", selected: "No category"
    click_link "Cancel"
    assert_current_path users_budget_account_transactions_path(@plan.public_id, @checking.public_id)
    assert_equal before, [ @plan.transactions.count, @checking.reload.balance ]

    visit users_budget_payees_path(@plan.public_id)
    within("#payee-#{cafe.public_id}") do
      find("summary", text: "Category suggestions for manual transactions: Off").click
      click_button "Turn on category suggestions"
    end
    assert_text "Category suggestions for new manual transactions are on for Cafe."
    visit new_form
    assert_selector "[data-field-ready=true]", minimum: 2
    fill_in "Payee", with: "Cafe"
    find_field("Payee").send_keys(:tab)
    assert_select "Category", selected: "Groceries fixture"
  end

  test "an opted-out payee saves a blank category, but a manually picked category still saves" do
    cafe = @plan.payees.find_by!(name: "Cafe")
    cafe.update!(manual_category_suggestions: false)
    [ nil, @dining ].each do |category|
      visit new_form
      assert_selector "[data-field-ready=true]", minimum: 2
      fill_in "Payee", with: "Cafe"
      find_field("Payee").send_keys(:tab)
      assert_select "Category", selected: "No category"
      select category.name, from: "Category" if category
      fill_in "Outflow", with: "1"
      assert_difference -> { @plan.transactions.count }, 1 do
        click_button "Save", exact: true
        assert_text "Transaction saved."
      end
      saved = @checking.transactions.order(:id).last
      assert_equal cafe.id, saved.payee_id
      assert_equal(-1_000, saved.amount)
      category ? assert_equal(category.id, saved.category_id) : assert_nil(saved.category_id)
    end
  end

  test "Save rechecks a suggestion when another tab has since disabled it" do
    cafe = @plan.payees.find_by!(name: "Cafe")
    visit new_form
    assert_selector "[data-field-ready=true]", minimum: 2
    fill_in "Payee", with: "Cafe"
    find_field("Payee").send_keys(:tab)
    assert_select "Category", selected: "Groceries fixture"

    cafe.update!(manual_category_suggestions: false)
    fill_in "Outflow", with: "1"
    assert_difference -> { @plan.transactions.count }, 1 do
      click_button "Save", exact: true
      assert_text "Transaction saved."
    end
    saved = @checking.transactions.order(:id).last
    assert_equal cafe.id, saved.payee_id
    assert_nil saved.category_id
  end

  private
    def reject_two_amounts
      fill_in "Outflow", with: "5"
      fill_in "Inflow", with: "2"
      click_button "Save", exact: true
      assert_text "Enter an outflow or an inflow, not both."
      assert_selector "[data-field-ready=true]", minimum: 2
    end

    def snapshot = [ @plan.transactions.count, @plan.payees.count, @checking.reload.balance, @plan.reload.knowledge ]

    def new_form = new_users_budget_account_transaction_path(@plan.public_id, @checking.public_id)

    def post_row(account:, payee:, category:, amount:)
      @writer.persist_new!(@writer.build("account_id" => account.public_id, "date" => Date.current.iso8601,
        "payee_name" => payee, "category_id" => category&.public_id, "amount" => amount, "cleared" => "uncleared"))
    end
end
