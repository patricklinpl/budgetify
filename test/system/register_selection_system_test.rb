require "application_system_test_case"

# #309 register row selection in a real browser: tick rows, read the bar count,
# open the Export Transactions dialog and cancel it (no side effect).
class RegisterSelectionSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    plan = PlanLifecycle.create_plan(@user, name: "Selection plan")
    account = Account.open!(budget: plan, attributes: { "name" => "Savings", "type" => "savings", "balance" => 45_000 })
    writer = TransactionWriter.new(plan)
    %w[Alpha Beta].each_with_index do |payee, i|
      writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601, "amount" => -(i + 1) * 1000, "payee_name" => payee, "cleared" => "uncleared"))
    end
    visit users_budget_account_transactions_path(plan.public_id, account.public_id)
  end

  test "ticking rows shows the selected count and Export opens a dialog that Cancel closes" do
    assert_selector ".register-selection-bar", visible: :hidden
    find("input[aria-label='Select transaction #{Date.current.iso8601} Alpha']").click
    assert_selector ".register-selection-bar", text: "1 Transaction"
    find("input[aria-label='Select transaction #{Date.current.iso8601} Beta']").click
    assert_selector ".register-selection-bar", text: "2 Transactions"
    click_button "Export 2 Transactions"
    assert_selector "dialog#dlg-export-selected[open] h2", text: "Export Transactions"
    within("dialog#dlg-export-selected") { click_button "Cancel" }
    assert_no_selector "dialog#dlg-export-selected[open]"
    assert_selector ".register-selection-bar", text: "2 Transactions"
  end
end
