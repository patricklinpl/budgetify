require "application_system_test_case"

# #409 / #410 in a real browser: type an amount on the next-month page, see
# both months change, Undo, open the Ready to Assign breakdown, Escape.
class NextMonthAssignSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Next month plan")
    @december = Date.current.beginning_of_month
    @january = @december.next_month
    account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 0 })
    inflow = @plan.categories.not_deleted.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
    @category = @plan.category_groups.create!(name: "Everyday").categories.create!(budget: @plan, name: "Zebra fund")
    writer = TransactionWriter.new(@plan)
    writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601, "amount" => 1_000_000,
      "category_id" => inflow.public_id, "payee_name" => "Pay"))
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  def header_amount = find(".shell-pill-amount").text

  test "assign in next month changes both months, Undo restores them, and the breakdown opens and closes with Escape" do
    visit users_budget_path(@plan.public_id, month: @january.strftime("%Y-%m"))
    assert_selector "[data-controller~=field][data-field-ready=true]", minimum: 1, visible: :all
    assert_selector "dd.money button", text: "$1,000.00"

    find("[data-testid='assigned-editor-#{@category.public_id}']").click
    field = find_field("Assigned for Zebra fund")
    field.set("40")
    field.send_keys(:enter)
    assert_selector "dd.money button", text: "$960.00"
    assert_selector "[data-testid='assigned-editor-#{@category.public_id}']", text: "$40.00"

    visit users_budget_path(@plan.public_id)
    assert_equal "$960.00", header_amount
    find("a[aria-label='Next month']").click
    assert_selector "dd.money button", text: "$960.00"

    find("[data-testid='assigned-editor-#{@category.public_id}']").click
    find_field("Assigned for Zebra fund").set("55")
    find_field("Assigned for Zebra fund").send_keys(:enter)
    assert_selector "[data-testid='assigned-editor-#{@category.public_id}']", text: "$55.00"
    assert_selector "dd.money button", text: "$945.00"
    click_button "Undo"
    assert_selector "[data-testid='assigned-editor-#{@category.public_id}']", text: "$40.00"
    assert_selector "dd.money button", text: "$960.00"

    # Ctrl+Y redoes the next-month step and Ctrl+Z undoes it again.
    find("body").send_keys([ :control, "y" ])
    assert_selector "[data-testid='assigned-editor-#{@category.public_id}']", text: "$55.00"
    assert_selector "dd.money button", text: "$945.00"
    find("body").send_keys([ :control, "z" ])
    assert_selector "[data-testid='assigned-editor-#{@category.public_id}']", text: "$40.00"
    assert_selector "dd.money button", text: "$960.00"

    find("[data-testid=ready-breakdown-trigger]").click
    assert_selector "#ready-breakdown-panel", visible: :visible
    assert_selector "#ready-breakdown-panel dt", text: "Ready to Assign left over from #{@december.strftime('%B')}"
    # Focus goes to the panel; Escape closes it and returns focus to the button.
    assert_equal find("#ready-breakdown-panel").native, page.driver.browser.switch_to.active_element
    page.driver.browser.action.send_keys(:escape).perform
    assert_no_selector "#ready-breakdown-panel", visible: :visible
    assert_equal find("[data-testid=ready-breakdown-trigger]").native, page.driver.browser.switch_to.active_element

    # It also closes when focus leaves it.
    find("[data-testid=ready-breakdown-trigger]").click
    assert_selector "#ready-breakdown-panel", visible: :visible
    find("#ready-breakdown-panel").send_keys([ :shift, :tab ])
    find("[data-testid=ready-breakdown-trigger]").send_keys([ :shift, :tab ])
    assert_no_selector "#ready-breakdown-panel", visible: :visible
  end
end
