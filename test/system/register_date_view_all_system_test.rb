require "application_system_test_case"

class RegisterDateViewAllSystemTest < ApplicationSystemTestCase
  test "View All restores date-hidden rows and keeps other register settings" do
    user = users(:one)
    plan = PlanLifecycle.create_plan(user, name: "Date filter plan")
    account = Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    writer = TransactionWriter.new(plan)
    purchase = writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601,
      "payee_name" => "Cafe", "amount" => -12_000, "cleared" => "uncleared", "approved" => true))
    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit users_budget_account_transactions_path(plan.public_id, account.public_id)
    totals = find(".shell-balance-summary").text
    assert_includes totals, "$88.00"
    assert_no_link "View All", exact: true
    # Register display state travels in the toggle links' hrefs, rendered
    # from the current page's params: clicking a stale link would drop the
    # previous toggle. Wait for each toggle's post-navigation page (its link
    # text flips, and the running-balance column appears) before the next.
    click_link "Show Reconciled", exact: true
    assert_link "Hide Reconciled", exact: true
    click_link "Show Running Balance", exact: true
    assert_link "Hide Running Balance", exact: true
    assert_selector 'td[data-label="Running Balance"]'
    click_link "Hide Flags", exact: true
    assert_link "Show Flags", exact: true
    purchase_state = purchase.reload.attributes
    knowledge = plan.reload.server_knowledge

    click_link "Last month", exact: true
    assert_text "No transactions match the current filters."
    assert_equal totals, find(".shell-balance-summary").text
    within(".register-page__hidden", text: "2 transactions hidden by filters.") do
      click_link "View All", exact: true
    end
    assert_selector 'nav[aria-label="Dates"] a[aria-current=true]', exact_text: "All dates"
    assert_no_link "View All", exact: true
    assert_selector "td[data-label=Payee]", exact_text: "Cafe"
    assert_selector "td[data-label=Payee]", exact_text: "Starting Balance"
    assert_selector 'td[data-label="Running Balance"] .money', exact_text: "$88.00"
    assert_no_selector "td[data-label=Flag]"
    assert_link "Hide Reconciled", exact: true
    assert_equal totals, find(".shell-balance-summary").text
    assert_equal purchase_state, purchase.reload.attributes
    assert_equal knowledge, plan.reload.server_knowledge

    fill_in "Search transactions", with: "No such payee"
    click_button "Search", exact: true
    assert_text "No transactions match the current filters."
    assert_no_link "View All", exact: true
    click_link "Last month", exact: true
    assert_text "No transactions match the current filters."
    assert_no_link "View All", exact: true
    assert_field "Search transactions", with: "No such payee"
  end
end
