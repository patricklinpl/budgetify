require "application_system_test_case"

# Reconcile prompt and reconciled headline in a real browser (#63 REC-01,
# REC-02, REC-06). Reference fixture: Savings cleared 100 / uncleared -55 /
# working 45, Not Yet Reconciled. Native clicks and keys.
class ReconcilePromptSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Prompt plan")
    @account = @plan.accounts.create!(name: "Savings", type: "savings")
    writer = TransactionWriter.new(@plan)
    [ [ 100_000, "cleared", "Opening" ], [ -30_000, "uncleared", "Distribution" ], [ -25_000, "uncleared", "Groceries" ] ].each do |amount, cleared, payee|
      writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601,
        "amount" => amount, "payee_name" => payee, "cleared" => cleared))
    end
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  def balances = @account.reload.then { |a| [ a.cleared_balance, a.uncleared_balance, a.balance ] }

  def open_prompt
    assert_selector "[data-controller~=dialog][data-dialog-ready=true]"
    assert_selector "[data-controller~=reconcile-prompt]", visible: :all
    settled_click(:link, "Reconcile")
    assert_selector "dialog#reconcile-dialog[open]"
  end

  test "Yes reconciles, the headline reads Reconciled, and a second Yes is its own Undo step" do
    visit users_budget_account_transactions_path(@plan.public_id, @account.public_id)
    assert_text "Not Yet Reconciled"
    open_prompt
    within("dialog#reconcile-dialog") do
      assert_text "Is your current balance $100.00?", normalize_ws: true
      find("summary", text: "How do I find my account balance?").click
      assert_text "latest statement"
    end
    send_keys :escape
    assert_no_selector "dialog#reconcile-dialog[open]"
    assert_equal 0, @account.transactions.where(cleared: "reconciled").count

    open_prompt
    within("dialog#reconcile-dialog") { settled_click_button "Yes" }
    assert_text "Reconciled."
    assert_text "Reconciled a few seconds ago"
    assert_equal [ 100_000, -55_000, 45_000 ], balances
    first = @account.reload.last_reconciled_at

    open_prompt
    within("dialog#reconcile-dialog") { settled_click_button "Yes" }
    assert_text "Reconciled."
    assert_operator @account.reload.last_reconciled_at, :>, first
    assert_equal 0, @account.transactions.where(memo: Account::RECONCILIATION_MEMO).count

    settled_click_button "Undo"
    assert_text "Undid reconciling the account."
    assert_text "Reconciled a few seconds ago"
    assert_equal first, @account.reload.last_reconciled_at
    settled_click_button "Undo"
    assert_text "Not Yet Reconciled"
    assert_nil @account.reload.last_reconciled_at
    assert_equal "cleared", @account.transactions.find_by!(amount: 100_000).cleared
  end

  test "No asks for the balance in the dialog, Back returns, and the adjustment finishes on the review page" do
    visit users_budget_account_transactions_path(@plan.public_id, @account.public_id)
    open_prompt
    within("dialog#reconcile-dialog") do
      settled_click_button "No"
      assert_field "What is your current account balance?", focused: true
      settled_click_button "Back"
      assert_text "Is your current balance $100.00?", normalize_ws: true
      settled_click_button "No"
      fill_in "What is your current account balance?", with: "95"
      settled_click_button "Review difference"
    end
    assert_text "-$5.00"
    settled_click_button "Create Adjustment & Finish"
    assert_text "Reconciled. One adjustment of -$5.00 was recorded."
    assert_text "Reconciled a few seconds ago"
    assert_equal [ 95_000, -55_000, 40_000 ], balances
  end
end
