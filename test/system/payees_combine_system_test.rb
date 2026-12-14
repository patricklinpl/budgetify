require "application_system_test_case"

# #65 payees manager in a real browser: Combine with Undo and Redo (PAYEE-03)
# and Hide/Unhide with suggestion suppression (PAYEE-02). Synthetic data.
class PayeesCombineSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Combine system plan")
    @cash = Account.open!(budget: @plan, attributes: { "name" => "TEST Cash", "type" => "checking", "balance" => 500_000 })
    @alpha = @plan.payees.create!(name: "TEST Purchase Alpha")
    @beta = @plan.payees.create!(name: "TEST Purchase Beta")
    writer = TransactionWriter.new(@plan)
    [ @alpha, @beta ].each do |payee|
      writer.persist_new!(writer.build("account_id" => @cash.public_id, "date" => Date.current.iso8601, "amount" => -100_000,
        "payee_id" => payee.public_id, "cleared" => "uncleared"))
    end
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit users_budget_payees_path(@plan.public_id)
    assert_selector "[data-dialog-ready=true]"
  end

  def select_payee(name) = find("input[aria-label='Select #{name}']").check
  def balance = @cash.reload.balance

  test "Combine opens a dialog, Cancel changes nothing, Combine then Undo and Redo" do
    assert_button "Combine", disabled: true
    select_payee("TEST Purchase Alpha")
    assert_text "1 payee selected"
    assert_button "Combine", disabled: true
    select_payee("TEST Purchase Beta")
    assert_text "2 payees selected"
    click_button "Combine"
    within("dialog#dlg-combine-payees") do
      assert_selector "li", text: "TEST Purchase Alpha"
      assert_selector "li", text: "TEST Purchase Beta"
      assert_field "Combine into", with: "TEST Purchase Alpha", focused: true
      click_button "Cancel"
    end
    assert_no_selector "dialog#dlg-combine-payees[open]"
    assert_not @beta.reload.deleted

    before = balance
    click_button "Combine"
    within("dialog#dlg-combine-payees") do
      fill_in "Combine into", with: "TEST Combined"
      click_button "Combine"
    end
    assert_text "Combined 2 payees into TEST Combined."
    assert_field "Name of payee TEST Combined"
    assert_selector ".payee-list__row", text: "2 transactions"
    assert_no_field "Name of payee TEST Purchase Beta"
    assert_equal before, balance

    click_button "Undo"
    assert_text "Undid combining the payees."
    assert_field "Name of payee TEST Purchase Alpha"
    assert_field "Name of payee TEST Purchase Beta"
    [ "TEST Purchase Alpha", "TEST Purchase Beta" ].each { |name| assert_selector ".payee-list__row", text: /#{name}.*1 transaction\b/m }
    assert_equal before, balance

    click_button "Redo"
    assert_text "Redid combining the payees."
    assert_field "Name of payee TEST Combined"
    assert_no_field "Name of payee TEST Purchase Beta"
    assert_equal before, balance

    visit users_budget_payees_path(@plan.public_id)
    assert_field "Name of payee TEST Combined"
    assert_button "Undo", disabled: true
  end

  test "Hide moves a payee to Hidden Payees and out of the transaction editor's suggestions" do
    within(".payee-list__row", text: "TEST Purchase Beta") { click_button "Hide" }
    assert_text "TEST Purchase Beta is hidden."
    within("ul[aria-label='Hidden Payees']") { assert_field "Name of payee TEST Purchase Beta" }

    visit new_users_budget_account_transaction_path(@plan.public_id, @cash.public_id)
    options = page.all("#transaction_payee_options option", visible: :all).map { |o| o[:value] }
    assert_includes options, "TEST Purchase Alpha"
    assert_not_includes options, "TEST Purchase Beta"

    visit users_budget_payees_path(@plan.public_id)
    within("ul[aria-label='Hidden Payees']") { click_button "Unhide" }
    assert_text "TEST Purchase Beta is no longer hidden."
    within("ul[aria-label='Payees']") { assert_field "Name of payee TEST Purchase Beta" }
    assert_no_selector "ul[aria-label='Hidden Payees']"
  end

  test "the manager with selection and hidden payees does not scroll sideways at 390px" do
    @beta.update!(hidden: true)
    page.driver.browser.manage.window.resize_to(390, 844)
    visit users_budget_payees_path(@plan.public_id)
    select_payee("TEST Purchase Alpha")
    assert_operator page.evaluate_script("document.documentElement.scrollWidth"), :<=, page.evaluate_script("document.documentElement.clientWidth")
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end
end
