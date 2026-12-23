require "application_system_test_case"

class PayeesCleanupSystemTest < ApplicationSystemTestCase
  test "selecting nine unused payees leaves the used payee and its balance after reload" do
    user = users(:one)
    plan = PlanLifecycle.create_plan(user, name: "Payee cleanup proof")
    account = Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 0 })
    used = plan.payees.create!(name: "Fixture Market (used)")
    unused = (1..9).map { |i| plan.payees.create!(name: "Fixture unused #{i}") }
    writer = TransactionWriter.new(plan)
    writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601, "amount" => 15_000,
      "payee_id" => used.public_id, "cleared" => "uncleared"))
    rule = unused.first.rename_rules.create!(operator: "contains", text: "AUD Import Store")
    before = account.reload.balance

    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit users_budget_payees_path(plan.public_id)
    assert_selector "[data-dialog-ready=true]"
    save_screenshot(ENV.fetch("PAYEE_CLEANUP_INITIAL")) if ENV["PAYEE_CLEANUP_INITIAL"]
    find("input[aria-label='Select Fixture Market (used)']").check
    assert_button "Select 9 unused payees"
    assert_button "Delete Selected", disabled: true
    click_button "Select 9 unused payees"
    assert_text "9 payees selected"
    assert_selector "input[aria-label='Select Fixture Market (used)']:not(:checked)"
    save_screenshot(ENV.fetch("PAYEE_CLEANUP_SELECTED")) if ENV["PAYEE_CLEANUP_SELECTED"]
    click_button "Delete Selected"
    assert_text "Deleted 9 unused payees."
    assert_no_field "Name of payee Fixture unused 1"
    save_screenshot(ENV.fetch("PAYEE_CLEANUP_DONE")) if ENV["PAYEE_CLEANUP_DONE"]
    click_button "Undo"
    assert_text "Undid deleting unused payees."
    assert_field "Name of payee Fixture unused 1"
    assert unused.none? { |payee| payee.reload.deleted? }
    assert_equal rule.id, unused.first.rename_rules.reload.sole.id
    assert_equal before, account.reload.balance
    save_screenshot(ENV.fetch("PAYEE_CLEANUP_UNDO")) if ENV["PAYEE_CLEANUP_UNDO"]
    click_button "Redo"
    assert_text "Redid deleting unused payees."
    visit users_budget_payees_path(plan.public_id)
    assert_field "Name of payee Fixture Market (used)"
    assert_no_field "Name of payee Fixture unused 1"
    assert unused.all? { |payee| payee.reload.deleted? }
    assert_equal before, account.reload.balance
    assert_equal used.id, plan.transactions.not_deleted.find_by!(amount: 15_000).payee_id
    page.driver.browser.manage.window.resize_to(390, 844)
    # The phone media query collapses the sidebar asynchronously after resize.
    assert_selector ".app-shell.app-shell--collapsed"
    assert_operator page.evaluate_script("document.documentElement.scrollWidth"), :<=, page.evaluate_script("document.documentElement.clientWidth")
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  test "a payee used after the manager loaded prevents deleting either selection" do
    user = users(:one)
    plan = PlanLifecycle.create_plan(user, name: "Payee cleanup stale selection")
    account = Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 0 })
    first = plan.payees.create!(name: "Fixture now used")
    other = plan.payees.create!(name: "Fixture still unused")
    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit users_budget_payees_path(plan.public_id)
    click_button "Select 2 unused payees"

    writer = TransactionWriter.new(plan)
    writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601, "amount" => 1_000,
      "payee_id" => first.public_id, "cleared" => "uncleared"))
    before = plan.reload.server_knowledge
    click_button "Delete Selected"
    assert_selector "[role=alert]", text: "No payees were deleted."
    assert_field "Name of payee Fixture still unused"
    assert_field "Name of payee Fixture now used"
    assert_equal before, plan.reload.server_knowledge
    assert_not first.reload.deleted?
    assert_not other.reload.deleted?
    save_screenshot(ENV.fetch("PAYEE_CLEANUP_REFUSED")) if ENV["PAYEE_CLEANUP_REFUSED"]
  end
end
