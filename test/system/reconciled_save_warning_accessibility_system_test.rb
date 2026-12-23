require "application_system_test_case"

class ReconciledSaveWarningAccessibilitySystemTest < ApplicationSystemTestCase
  SURVIVES_CANCEL = "Survives Cancel: the editor stays open with your typed values and nothing is saved."
  TRANSACTION_WARNING = "Saving your changes to this reconciled transaction may bring your reconciliation out of balance."

  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Reconciled Save audit")
    @account = @plan.accounts.create!(name: "Checking", type: "checking")
    @writer = TransactionWriter.new(@plan)
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  test "ordinary reconciled Save links the consequence and Cancel behavior" do
    row = reconciled_row("amount" => 100_000, "payee_name" => "Opening")
    visit edit_users_budget_account_transaction_path(@plan.public_id, @account.public_id, row.public_id)
    assert_selector "[data-controller~=field][data-field-ready=true]"
    fill_in "Inflow", with: "101"
    assert_save_warning("Save", "Transaction", "ordinary", TRANSACTION_WARNING) do
      assert_field "Inflow", with: "101"
    end
  end

  test "paired reconciled transfer Save links both consequence lines and Cancel behavior" do
    destination = @plan.accounts.create!(name: "Savings", type: "savings")
    row = reconciled_row("amount" => -40_000, "transfer_account_id" => destination.public_id)
    Transaction.transaction { @writer.set_cleared!(row.transfer_transaction, "reconciled") }
    visit edit_users_budget_account_transaction_path(@plan.public_id, @account.public_id, row.public_id)
    assert_selector "[data-controller~=field][data-field-ready=true]"
    fill_in "Outflow", with: "45"
    warning = "This transfer has already been reconciled in Savings. Any changes to this transaction will automatically modify the matching, reconciled transaction in Savings and may bring the reconciliation out of balance."
    assert_save_warning("Save", "Transfer", "transfer", warning) do
      assert_field "Outflow", with: "45"
    end
  end

  test "reconciled split Save links the consequence and Cancel behavior" do
    group = @plan.category_groups.create!(name: "Everyday")
    bills = group.categories.create!(budget: @plan, name: "Bills")
    dining = group.categories.create!(budget: @plan, name: "Dining")
    row = reconciled_row("amount" => -20_000, "payee_name" => "Mixed",
      "subtransactions" => [ { "amount" => -12_000, "category_id" => bills.public_id }, { "amount" => -8_000, "category_id" => dining.public_id } ])
    visit edit_users_budget_account_transaction_split_path(@plan.public_id, @account.public_id, row.public_id)
    assert_selector "[data-controller~=field][data-field-ready=true]"
    fill_in "split_outflow", with: "25"
    fill_in "split_rows_0_outflow", with: "17"
    assert_save_warning("Save split", "Transaction", "split", TRANSACTION_WARNING) do
      assert_field "split_outflow", with: "25"
      assert_field "split_rows_0_outflow", with: "17"
    end
  end

  private
    def reconciled_row(attributes)
      @writer.persist_new!(@writer.build({ "account_id" => @account.public_id, "date" => Date.current.iso8601, "cleared" => "reconciled" }.merge(attributes)))
    end

    def saved_state
      [ @plan.accounts.order(:id).map(&:attributes), @plan.transactions.order(:id).map(&:attributes), @plan.reload.knowledge ]
    end

    def assert_save_warning(button, title_kind, image, consequence)
      before = saved_state
      settled_click_button button, exact: true
      assert_selector "#dlg-reconciled-save[open] button:focus", exact_text: "Cancel"
      save_screenshot("reconciled-save-description-#{image}.png") if ENV["RECONCILED_SAVE_DESCRIPTION_PROOF"]
      browser = page.driver.browser
      root = browser.execute_cdp("DOM.getDocument").fetch("root").fetch("nodeId")
      dialog = browser.execute_cdp("DOM.querySelector", nodeId: root, selector: "#dlg-reconciled-save").fetch("nodeId")
      alert = browser.execute_cdp("Accessibility.getPartialAXTree", nodeId: dialog, fetchRelatives: false).fetch("nodes").first
      assert_equal "alertdialog", alert.dig("role", "value")
      assert_includes alert.dig("name", "value"), "Save Changes to Reconciled #{title_kind}"

      within("#dlg-reconciled-save") { settled_click_button "Cancel" }
      assert_no_selector "#dlg-reconciled-save[open]"
      assert_selector "button[data-dialog-id=dlg-reconciled-save]:focus", exact_text: button
      yield
      assert_equal before, saved_state
      assert_equal "#{consequence} #{SURVIVES_CANCEL}", alert.dig("description", "value")
    end
end
