require "application_system_test_case"

# #59 grid filter chips in a real browser, normal clicks only: click a chip, assert
# the URL and the listed rows, click All to restore. [engineering] The chips are
# links to GET ?filter=; this app's own choice. Synthetic data.
class BudgetGridFiltersSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Chip plan")
    @plan.categories.where(internal: false).update_all(deleted: true)
    @plan.category_groups.where(internal: false).update_all(deleted: true)
    account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    group = @plan.category_groups.create!(name: "Needs")
    @groceries = group.categories.create!(budget: @plan, name: "Groceries")
    dining = group.categories.create!(budget: @plan, name: "Dining")
    loan = group.categories.create!(budget: @plan, name: "Loan")
    MonthAssignment.set!(budget: @plan, category: dining, month: Date.current.beginning_of_month, amount: 10_000, user: @user)
    writer = TransactionWriter.new(@plan)
    writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601, "amount" => -30_000,
      "payee_name" => "Lender", "category_id" => loan.public_id, "cleared" => "uncleared"))
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit users_budget_path(@plan.public_id)
  end

  def rows = all("tr.data-table__row .budget-grid__label").map { |cell| cell.text.strip }

  teardown { page.driver.browser.manage.window.resize_to(1400, 1400) }

  # Retries until the listed rows match, so a Turbo page swap cannot leave a stale node.
  def assert_rows(expected)
    page.document.synchronize { raise Capybara::ExpectationNotMet, "rows #{rows.inspect}" unless rows.sort == expected.sort }
  end

  test "clicking the chips filters the grid and All restores it" do
    assert_rows %w[Dining Groceries Loan]
    click_link "Money Available"
    assert_current_path(/filter=money_available/)
    assert_rows %w[Dining]
    assert_text "2 categories hidden by the Money Available filter"
    within(".shell-chips") { click_link "1 Overspent", exact: true }
    assert_current_path(/filter=overspent/)
    assert_rows %w[Loan]
    click_link "All"
    assert_no_current_path(/filter=/)
    assert_rows %w[Dining Groceries Loan]
  end

  test "Overspent counts visible overspent rows and disappears after the last one is covered" do
    account = @plan.accounts.find_by!(name: "Checking")
    writer = TransactionWriter.new(@plan)
    writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601, "amount" => -5_000,
      "payee_name" => "Grocer", "category_id" => @groceries.public_id, "cleared" => "uncleared"))
    dining = @plan.categories.find_by!(name: "Dining")
    MonthAssignment.set!(budget: @plan, category: dining, month: Date.current.beginning_of_month, amount: 45_000, user: @user)
    visit users_budget_path(@plan.public_id)
    within(".shell-chips") { click_link "2 Overspent", exact: true }
    assert_current_path(/filter=overspent/)
    assert_rows %w[Groceries Loan]
    assert_selector ".shell-chip[aria-current=true]", exact_text: "2 Overspent"
    refresh
    assert_rows %w[Groceries Loan]

    find("a[aria-label='Cover overspending for Groceries']").click
    assert_text "Groceries is overspent by $5.00"
    settled_click_button "Cover $5.00"
    assert_text "Groceries overspending of $5.00 covered from Dining."
    within(".shell-chips") { click_link "1 Overspent", exact: true }
    assert_rows %w[Loan]

    find("a[aria-label='Cover overspending for Loan']").click
    assert_text "Loan is overspent by $30.00"
    settled_click_button "Cover $30.00"
    assert_text "Loan overspending of $30.00 covered from Dining."
    assert_no_selector ".shell-chip", text: /Overspent/
    assert_rows %w[Dining Groceries Loan]

    visit users_budget_path(@plan.public_id, filter: "overspent")
    assert_text "No categories match this filter."
    assert_no_selector ".shell-chip", text: /Overspent/
    within(".shell-chips") { click_link "All", exact: true }
    assert_rows %w[Dining Groceries Loan]
    assert_no_current_path(/filter=/)
  end

  test "Underfunded shows the target and overspent row, then All restores the grid" do
    MonthlyTarget.set!(@groceries, 200_000, month: Date.current.beginning_of_month)
    before = [ @plan.reload.knowledge, MonthCategory.order(:id).map(&:attributes), MoneyMovement.count, UndoStep.count ]
    assert_rows %w[Dining Groceries Loan]
    within ".shell-chips" do
      click_link "Underfunded"
    end
    assert_current_path(/filter=underfunded/)
    assert_rows %w[Groceries Loan]
    assert_text "1 category hidden by the Underfunded filter"
    refresh
    assert_rows %w[Groceries Loan]
    click_link "View All"
    assert_no_current_path(/filter=/)
    assert_rows %w[Dining Groceries Loan]
    assert_equal before, [ @plan.reload.knowledge, MonthCategory.order(:id).map(&:attributes), MoneyMovement.count, UndoStep.count ]
  end

  test "the Underfunded view finds a scheduled shortfall without changing Auto-Assign" do
    travel_to Date.current.beginning_of_month + 14 do
      month = Date.current.beginning_of_month
      account = @plan.accounts.find_by!(name: "Checking")
      this_payee, future_payee = [ "This month bill", "Next month bill" ].map { |name| @plan.payees.create!(name: name) }
      future_category = @groceries.category_group.categories.create!(budget: @plan, name: "Next month only")
      due = Date.current + 7
      bill = @plan.scheduled_transactions.create!(account: account, category: @groceries, payee: this_payee,
        date_first: due, date_next: due, frequency: "never", amount: -25_000)
      later = month.next_month + 1
      @plan.scheduled_transactions.create!(account: account, category: future_category, payee: future_payee,
        date_first: later, date_next: later, frequency: "never", amount: -25_000)
      MonthAssignment.set!(budget: @plan, category: @groceries, month: month, amount: 24_990, user: @user)
      visit users_budget_path(@plan.public_id)
      before = [ @plan.reload.knowledge, Transaction.count, ScheduledTransaction.order(:id).map(&:attributes), UndoStep.count ]
      within(".shell-chips") { click_link "Underfunded" }
      assert_current_path(/filter=underfunded/)
      assert_rows %w[Groceries Loan]
      assert_selector "[data-underfunded-scope]", text: /Auto-Assign still exclude scheduled-only shortfalls/
      assert_selector "[aria-labelledby='shell-auto-title'] li", text: /Underfunded\s*\$30\.00/
      refresh
      assert_rows %w[Groceries Loan]
      assert_equal before, [ @plan.reload.knowledge, Transaction.count, ScheduledTransaction.order(:id).map(&:attributes), UndoStep.count ]

      MonthAssignment.set!(budget: @plan, category: @groceries, month: month, amount: 25_000, user: @user)
      refresh
      assert_rows %w[Loan]
      visit users_budget_account_transactions_path(@plan.public_id, account.public_id)
      within("tr.data-table__row--scheduled", text: "This month bill") { settled_click_button "Enter Now" }
      with_input_diagnostics("Enter Now for the current-month control") do
        assert_text "Entered the scheduled transaction."
        assert_selector "tr.data-table__row--scheduled", text: "Next month bill", count: 1
        assert_selector "tr.data-table__row:not(.data-table__row--scheduled) td[data-label=Payee]", text: "This month bill"
      end
      assert bill.reload.deleted?
      visit users_budget_path(@plan.public_id, filter: "underfunded")
      assert_rows %w[Loan]
      assert_selector "[aria-labelledby='shell-auto-title'] li", text: /Underfunded\s*\$30\.00/
    end
  end

  test "Overfunded keeps only the just-over target and View All restores the other rows" do
    month = Date.current.beginning_of_month
    Account.open!(budget: @plan, attributes: { "name" => "Additional synthetic cash", "type" => "checking", "balance" => 500_000 })
    group = @groceries.category_group
    exact = group.categories.create!(budget: @plan, name: "Exactly funded")
    above = group.categories.create!(budget: @plan, name: "Above target")
    [ [ @groceries, 99_990 ], [ exact, 100_000 ], [ above, 100_010 ] ].each do |category, amount|
      MonthlyTarget.set!(category, 100_000, month: month)
      category.month_categories.create!(month: month, budgeted: amount)
    end
    group.categories.find_by!(name: "Dining").month_categories.find_by!(month: month).update!(budgeted: 150_000)
    visit users_budget_path(@plan.public_id)
    assert_rows [ "Above target", "Dining", "Exactly funded", "Groceries", "Loan" ]
    before = [ @plan.reload.knowledge, MonthCategory.order(:id).map(&:attributes), Transaction.count, MoneyMovement.count, UndoStep.count ]
    within(".shell-chips") { click_link "Overfunded" }
    assert_current_path(/filter=overfunded/)
    assert_rows [ "Above target" ]
    assert_text "4 categories hidden by the Overfunded filter"
    assert_selector "[data-overfunded-scope]"
    refresh
    assert_rows [ "Above target" ]
    click_link "View All"
    assert_no_current_path(/filter=/)
    assert_rows [ "Above target", "Dining", "Exactly funded", "Groceries", "Loan" ]
    assert_equal before, [ @plan.reload.knowledge, MonthCategory.order(:id).map(&:attributes), Transaction.count, MoneyMovement.count, UndoStep.count ]
  end

  test "Snoozed filters to the snoozed target and All restores the grid" do
    month = Date.current.beginning_of_month
    @groceries.update!(goal_type: "NEED", goal_target: 200_000)
    MonthlyTarget.snooze!(@groceries, month: month, snoozed: true)

    click_link "Snoozed"
    assert_current_path(/filter=snoozed/)
    assert_rows %w[Groceries]
    assert_text "2 categories hidden by the Snoozed filter"
    click_link "All"
    assert_no_current_path(/filter=/)
    assert_rows %w[Dining Groceries Loan]
  end

  test "the filter survives toggling hidden categories" do
    @groceries.update!(hidden: true)
    visit users_budget_path(@plan.public_id, filter: "overspent")
    click_link "Show 1 hidden category"
    assert_current_path(/hidden=1/)
    assert_current_path(/filter=overspent/)
    assert_rows %w[Loan]
    click_link "Money Available"
    assert_current_path(/hidden=1/)
    assert_current_path(/filter=money_available/)
  end

  test "the plan page with a filter active does not scroll sideways at 390px" do
    page.driver.browser.manage.window.resize_to(390, 844)
    visit users_budget_path(@plan.public_id, filter: "money_available")
    assert_text "2 categories hidden by the Money Available filter"
    assert_operator page.evaluate_script("document.documentElement.scrollWidth"), :<=, page.evaluate_script("document.documentElement.clientWidth")
  end
end
