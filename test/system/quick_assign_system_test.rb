require "application_system_test_case"

# #409 quick assign in a real browser: the link in the plan row and in next
# month's row, one click on a button, the notice, Undo and Redo, Hide Amounts
# and a 390 px window. Synthetic data; the real clock, so no month is named.
class QuickAssignSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Quick plan")
    @month = Date.current.beginning_of_month
    account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 0 })
    inflow = @plan.categories.not_deleted.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
    @category = @plan.category_groups.create!(name: "Everyday").categories.create!(budget: @plan, name: "Zebra fund")
    writer = TransactionWriter.new(@plan)
    writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601, "amount" => 1_000_000,
      "category_id" => inflow.public_id, "payee_name" => "Pay"))
    MonthAssignment.set!(budget: @plan, category: @category, month: @month.prev_month, amount: 100_000, user: @user)
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  def assigned(month) = MonthCategory.find_by(category_id: @category.id, month: month)&.budgeted.to_i

  test "plan page: Quick assign opens the page, one click assigns, the notice shows, Undo and Redo work, Hide Amounts masks the buttons, 390 px fits" do
    visit users_budget_path(@plan.public_id)
    find("a[aria-label='Quick assign for Zebra fund']").click
    assert_selector "h1", text: "Quick assign: Zebra fund"
    assert_selector ".quick-assign__button", text: /Assigned Last Month\s*\$100\.00/
    assert_selector ".quick-assign__button[disabled]", text: /Reset Assigned Amount/

    page.current_window.resize_to(390, 844)
    assert_equal 0, page.evaluate_script("document.documentElement.scrollWidth - document.documentElement.clientWidth")
    page.current_window.resize_to(*DESKTOP_WINDOW)
    find("#plan-menu-trigger").click
    within("#plan-menu") { click_button "Hide Amounts" }
    within("#hide-amounts-dialog[open]") { click_button "Continue" }
    assert_no_text "$100.00"
    assert_selector ".quick-assign__button .money", exact_text: DataTableHelper::HIDDEN_AMOUNT, minimum: 6
    page.execute_script("window.localStorage.removeItem('budgetify.hideAmounts')")
    page.refresh

    click_button "Assigned Last Month"
    assert_text "Zebra fund assigned $100.00."
    assert_equal 100_000, assigned(@month)
    click_button "Undo"
    assert_selector "[data-testid='assigned-editor-#{@category.public_id}']", text: "$0.00"
    assert_equal 0, assigned(@month)
    click_button "Redo"
    assert_selector "[data-testid='assigned-editor-#{@category.public_id}']", text: "$100.00"
    assert_equal 100_000, assigned(@month)
  ensure
    page.execute_script("window.localStorage.removeItem('budgetify.hideAmounts')")
    page.current_window.resize_to(*DESKTOP_WINDOW)
  end

  test "next month: the link on its page, one click sets next month's Assigned and returns to that page" do
    MonthAssignment.set!(budget: @plan, category: @category, month: @month, amount: 30_000, user: @user)
    visit users_budget_path(@plan.public_id, month: @month.next_month.strftime("%Y-%m"))
    find("a[aria-label='Quick assign for Zebra fund']").click
    assert_selector "h1", text: "Quick assign: Zebra fund"
    assert_selector ".quick-assign__button", text: /Assigned Last Month\s*\$30\.00/
    click_button "Assigned Last Month"
    assert_text "Zebra fund assigned $30.00."
    assert_current_path users_budget_path(@plan.public_id, month: @month.next_month.strftime("%Y-%m"))
    assert_equal 30_000, assigned(@month.next_month)
    click_button "Undo"
    assert_selector "[data-testid='assigned-editor-#{@category.public_id}']", text: "$0.00"
    assert_equal 0, assigned(@month.next_month)
  end
end
