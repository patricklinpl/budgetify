require "application_system_test_case"

# Reconcile confirmations bound to the displayed cleared balance, in a real
# browser (#63 REC-06). Two windows share one session.
class ReconcileStaleBalanceSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Stale browser plan")
    @account = @plan.accounts.create!(name: "Savings", type: "savings")
    @writer = TransactionWriter.new(@plan)
    add(100_000, "cleared")
    add(-30_000, "cleared")
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  def add(amount, cleared)
    @writer.persist_new!(@writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601,
      "amount" => amount, "payee_name" => "Shop", "cleared" => cleared))
  end

  def register = users_budget_account_transactions_path(@plan.public_id, @account.public_id)
  def reconcile_page = users_budget_account_reconciliation_path(@plan.public_id, @account.public_id)
  def reconciled = @account.transactions.where(cleared: "reconciled").count
  def adjustments = @account.transactions.where(memo: Account::RECONCILIATION_MEMO).count

  test "a popover Yes drawn before another session added a cleared row is refused, then confirmed fresh" do
    visit register
    assert_selector "[data-controller~=popover][data-popover-ready=true]"
    settled_click(:link, "Reconcile")
    assert_text "Is your current balance $70.00?", normalize_ws: true
    add(30_000, "cleared") # the other session
    within("#reconcile-popover") { settled_click_button "Yes" }
    assert_text "Your cleared balance changed to $100.00 since this page was shown."
    assert_text "Nothing was changed."
    assert_text "Is your account balance $100.00?"
    assert_equal 0, reconciled
    assert_nil @account.reload.last_reconciled_at
    click_button "Yes, reconcile"
    assert_text "Reconciled."
    assert_equal 3, reconciled
  end

  test "a stale Create Adjustment & Finish shows the new difference and needs a fresh Next" do
    visit reconcile_page
    fill_in "No, my balance is", with: "65"
    click_button "Review difference"
    assert_selector "dd", text: "-$5.00"
    click_button "Next"
    assert_text "Confirm adjustment"
    add(30_000, "cleared") # the other session
    click_button "Create Adjustment & Finish"
    assert_text "Your cleared balance changed to $100.00"
    assert_selector "dd", text: "-$35.00"
    assert_no_button "Create Adjustment & Finish"
    assert_equal 0, adjustments
    assert_equal 0, reconciled
    click_button "Next"
    assert_button "Create Adjustment & Finish"
    click_button "Create Adjustment & Finish"
    assert_text "One adjustment of -$35.00 was recorded."
    assert_equal 1, adjustments
  end

  test "Cancel on the review and confirmation pages keeps Undo and Redo" do
    visit register
    assert_selector "[data-controller~=popover][data-popover-ready=true]"
    settled_click(:link, "Reconcile")
    within("#reconcile-popover") { settled_click_button "Yes" }
    assert_text "Reconciled."
    assert_equal 2, reconciled

    # Review page: Cancel keeps Undo.
    settled_click(:link, "Reconcile")
    within("#reconcile-popover") { click_button "No"; fill_in "What is your current account balance?", with: "65"; click_button "Review difference" }
    assert_selector "dd", text: "-$5.00"
    click_link "Cancel"
    assert_text "Is your account balance $70.00?"
    visit_in_app_back_to_register
    assert_button "Undo", disabled: false

    # Confirmation page: Cancel keeps Undo.
    settled_click(:link, "Reconcile")
    within("#reconcile-popover") { click_button "No"; fill_in "What is your current account balance?", with: "65"; click_button "Review difference" }
    click_button "Next"
    assert_text "Confirm adjustment"
    click_link "Cancel"
    assert_text "Is your account balance $70.00?"
    visit_in_app_back_to_register
    assert_equal 0, adjustments
    assert_button "Undo", disabled: false

    settled_click_button "Undo"
    assert_text "Undid reconciling the account."
    assert_equal 0, reconciled
    assert_button "Redo", disabled: false

    # Cancel from review and from confirmation keeps Redo.
    settled_click(:link, "Reconcile")
    within("#reconcile-popover") { click_button "No"; fill_in "What is your current account balance?", with: "65"; click_button "Review difference" }
    click_link "Cancel"
    visit_in_app_back_to_register
    assert_button "Redo", disabled: false
    settled_click(:link, "Reconcile")
    within("#reconcile-popover") { click_button "No"; fill_in "What is your current account balance?", with: "65"; click_button "Review difference" }
    click_button "Next"
    click_link "Cancel"
    visit_in_app_back_to_register
    assert_button "Redo", disabled: false
    settled_click_button "Redo"
    assert_equal 2, reconciled
  end

  def visit_in_app_back_to_register
    click_link "Back to the register"
    assert_selector "[data-controller~=popover][data-popover-ready=true]"
  end
end
