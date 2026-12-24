require "application_system_test_case"

class RegisterDateViewAllSystemTest < ApplicationSystemTestCase
  test "REG-DATE-01 View applies the selected month immediately and reports its bounds" do
    travel_to Time.zone.local(2026, 11, 23, 12) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "November plan")
      account = Account.open!(budget: plan, attributes: { "name" => "Savings", "type" => "savings", "balance" => 100_000 })
      writer = TransactionWriter.new(plan)
      [ 25_000, 30_000 ].each do |amount|
        writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601,
          "payee_name" => "November purchase", "amount" => -amount, "cleared" => "uncleared"))
      end
      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit users_budget_account_transactions_path(plan.public_id, account.public_id, period: "this_month", flags: "0", reconciled: "1")
      assert_selector "td[data-label=Payee]", count: 3
      totals = find(".shell-balance-summary").text
      %w[$100.00 -$55.00 $45.00].each { |amount| assert_includes totals, amount }

      find_button("View", exact: true).send_keys(:enter)
      within("#register-view") do
        assert_text "Nov 2026 to Nov 2026"
        assert_selector "a", count: 6
        click_link "Last Month", exact: true
      end
      assert_no_selector "#register-view"
      assert_text "3 transactions hidden by filters."
      assert_no_selector "td[data-label=Payee]"
      assert_equal totals, find(".shell-balance-summary").text
      assert_link "View All", exact: true

      refresh
      click_button "View", exact: true
      within("#register-view") do
        assert_text "Oct 2026 to Oct 2026"
        assert_selector "a[aria-current=true]", exact_text: "Last Month"
        click_link "This Month", exact: true
      end
      assert_no_selector "#register-view"
      assert_selector "td[data-label=Payee]", count: 3
      assert_no_text "hidden by filters"
      assert_link "Show Flags", exact: true
      assert_link "Hide Reconciled", exact: true
      assert_equal totals, find(".shell-balance-summary").text
      assert_equal [ 100_000, -55_000, 45_000 ], [ account.reload.cleared_balance, account.uncleared_balance, account.balance ]
    end
  end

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
    page.driver.browser.manage.window.resize_to(390, 900)
    click_button "View", exact: true
    assert find("#register-view").evaluate_script("this.getBoundingClientRect().right <= innerWidth && this.getBoundingClientRect().left >= 0")
    find("#register-view a", text: "Last Month").send_keys(:escape)
    assert_no_selector "#register-view"
    assert_selector "button[popovertarget=register-view]:focus"
    click_button "View", exact: true
    within("#register-view") { click_link "Last Month", exact: true }
    assert_current_path(/period=last_month/)
    assert_text "No transactions match the current filters."
    assert_no_link "View All", exact: true
    assert_field "Search transactions", with: "No such payee"
  end
end
