require "application_system_test_case"

class FreshStartFlagLabelsSystemTest < ApplicationSystemTestCase
  test "Fresh Start carries custom flag labels without sharing edits or carrying posted transactions" do
    user = users(:one)
    source = PlanLifecycle.create_plan(user, name: "Household")
    other = PlanLifecycle.create_plan(user, name: "Separate plan")
    other.update!(flag_names: { "red" => "Separate red" })
    account = Account.open!(budget: source, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    writer = TransactionWriter.new(source)
    writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601,
      "payee_name" => "Corner Shop", "amount" => -12_000, "cleared" => "uncleared", "approved" => true))

    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit users_budget_account_transactions_path(source.public_id, account.public_id)
    find("input[aria-label$='Corner Shop']").click
    edit_red_flag("Receipt needed")
    assert_equal({ "red" => "Receipt needed" }, source.reload.flag_names)

    visit settings_users_budget_path(source.public_id)
    assert_selector "[data-controller~=dialog][data-dialog-ready]"
    settled_click_button "Fresh Start…"
    within("dialog[open]") { settled_click_button "Cancel" }
    assert_no_selector "dialog[open]"
    assert_equal 2, user.budgets.count

    settled_click_button "Fresh Start…"
    within("dialog[open]") do
      fill_in "New Plan Name", with: "Fresh with flags"
      settled_click_button "Create fresh plan"
    end
    assert_text "Fresh Start created a new plan"
    fresh = user.budgets.where.not(id: [ source.id, other.id ]).sole
    fresh_account = fresh.accounts.not_deleted.sole
    assert_equal 0, fresh_account.balance
    assert_equal 88_000, account.reload.balance
    assert_equal 2, source.transactions.not_deleted.count
    assert_equal 1, fresh.transactions.not_deleted.count

    fresh_register = users_budget_account_transactions_path(fresh.public_id, fresh_account.public_id)
    visit fresh_register
    assert_no_selector "td[data-label='Payee']", exact_text: "Corner Shop"
    find("input[data-selection-target='row']").click
    click_button "Flag"
    within("[role=menu][aria-label=Flag]") do
      assert_selector "[role=menuitemradio][data-flag-color=red]", text: "Receipt needed"
      assert_selector "[role=menuitemradio][data-flag-color=blue]", text: "Blue"
    end
    click_button "Edit Flags"
    fill_in "Red flag name", with: "Fresh plan only"
    click_button "Done"
    assert_text "Flag names saved."
    visit fresh_register
    find("input[data-selection-target='row']").click
    click_button "Flag"
    assert_selector "[role=menuitemradio][data-flag-color=red]", text: "Fresh plan only"
    assert_equal({ "red" => "Receipt needed" }, source.reload.flag_names)
    assert_equal({ "red" => "Separate red" }, other.reload.flag_names)
  end

  private
    def edit_red_flag(name)
      click_button "Flag"
      click_button "Edit Flags"
      fill_in "Red flag name", with: name
      click_button "Done"
      assert_text "Flag names saved."
    end
end
