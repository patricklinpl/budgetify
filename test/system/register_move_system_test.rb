require "application_system_test_case"

class RegisterMoveSystemTest < ApplicationSystemTestCase
  test "Cancel keeps the selected outflow in its account; confirming moves it to Savings" do
    user = users(:one)
    plan = PlanLifecycle.create_plan(user, name: "Move demo")
    cash = Account.open!(budget: plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 20_000 })
    savings = Account.open!(budget: plan, attributes: { "name" => "Savings", "type" => "savings", "balance" => 50_000 })
    writer = TransactionWriter.new(plan)
    writer.persist_new!(writer.build("account_id" => cash.public_id, "date" => Date.current.iso8601,
      "amount" => -7_000, "payee_name" => "Corner Shop", "memo" => "Synthetic memo", "cleared" => "cleared"))
    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit users_budget_account_transactions_path(plan.public_id, cash.public_id)
    find("input[aria-label='Select transaction #{Date.current.iso8601} Corner Shop']").click
    click_button "Move to Account"
    within("dialog#dlg-move-selected[open]") do
      select "Savings", from: "Destination account"
      save_screenshot("/downloads/budgetify-move-dialog.png") if ENV["MOVE_PROOF"] == "1"
      click_button "Cancel"
    end
    assert_no_selector "dialog#dlg-move-selected[open]"
    assert_selector "td[data-label=Payee]", text: "Corner Shop"
    click_button "Move to Account"
    within("dialog#dlg-move-selected[open]") do
      select "Savings", from: "Destination account"
      click_button "Move transaction"
    end
    assert_text "1 transaction moved."
    assert_no_selector "td[data-label=Payee]", text: "Corner Shop"
    visit users_budget_account_transactions_path(plan.public_id, savings.public_id)
    assert_selector "td[data-label=Payee]", text: "Corner Shop"
    assert_selector "td[data-label=Memo]", text: "Synthetic memo"
    save_screenshot("/downloads/budgetify-move-after.png") if ENV["MOVE_PROOF"] == "1"
  end
end
