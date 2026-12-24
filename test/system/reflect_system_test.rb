require "application_system_test_case"

# Real browser run of Reflect > Spending Breakdown (#64 slice 2). Native clicks
# and keys. The plan is synthetic; the loan 300 is the [engineering] categorized
# transfer shape, not reference paired-category parity. Set PROOF_DIR to save
# screenshots of each state.
class ReflectSystemTest < ApplicationSystemTestCase
  setup do
    travel_to Date.new(2026, 11, 30)
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Reflect plan")
    writer = TransactionWriter.new(@plan)
    cash = Account.open!(budget: @plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 1_000_000 })
    loan = Account.open!(budget: @plan, attributes: { "name" => "Loan", "type" => "personalLoan", "balance" => -500_000 })
    needs = @plan.category_groups.create!(name: "Test Needs")
    audit = @plan.category_groups.create!(name: "TEST Audit")
    loan_cat = audit.categories.create!(budget: @plan, name: "Loan payment")
    @groceries = needs.categories.create!(budget: @plan, name: "Groceries")
    add = lambda do |amount, date, cat, transfer: nil|
      attrs = { "account_id" => cash.public_id, "date" => date, "amount" => amount, "category_id" => cat.public_id, "payee_name" => "Shop" }
      attrs["transfer_account_id"] = loan.public_id if transfer
      writer.persist_new!(writer.build(attrs))
    end
    add.call(-300_000, "2026-11-10", loan_cat, transfer: true)
    add.call(-10_000, "2026-11-11", @groceries)
    add.call(-10_000, "2026-11-12", @groceries)
    add.call(-13_210, "2026-11-13", @groceries)
    add.call(-20_000, "2026-10-05", @groceries)
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  teardown { travel_back }

  test "Breakdown picker preserves only and empty, then resets to all" do
    writer = TransactionWriter.new(@plan)
    writer.persist_new!(writer.build("account_id" => @plan.accounts.find_by!(name: "Cash").public_id,
      "date" => "2026-11-10", "amount" => -7_000))
    visit users_budget_reflect_path(@plan.public_id)
    assert_selector "#reflect-total", exact_text: "$340.21"
    find("#breakdown-categories summary").click
    click_button "Select None"
    check "Uncategorized Transactions"
    click_button "Done"
    assert_selector "#reflect-total", exact_text: "$7.00"
    choose "Groups"
    click_button "Apply"
    within("table[aria-label='Spending by group']") { click_link "Uncategorized Transactions" }
    assert_selector "table[aria-label='Transactions for Uncategorized Transactions'] tbody tr", count: 1, text: "$7.00"
    find("a[aria-label='Close transactions for Uncategorized Transactions']").click
    assert_no_selector ".reflect-drilldown__head"
    find("#breakdown-categories summary").click
    click_button "Select None"
    click_button "Done"
    assert_selector "#reflect-total", exact_text: "$0.00"
    click_link "Reset"
    assert_selector "#breakdown-categories-trigger", exact_text: "All Categories"
    assert_selector "#reflect-total", exact_text: "$340.21"
  end

  def shot(name)
    dir = ENV["PROOF_DIR"]
    return unless dir
    FileUtils.mkdir_p(dir)
    page.save_screenshot(File.join(dir, "#{name}.png"))
  end

  test "sidebar to Reflect, range, filter, groups, drilldown, reset and keyboard" do
    visit users_budget_path(@plan.public_id)
    within(".app-shell-nav") { click_link "Reflect" }
    assert_current_path users_budget_reflect_path(@plan.public_id)
    assert_selector "h2", text: "Spending Breakdown"
    assert_selector "#reflect-total", text: "$333.21"
    assert_selector "#reflect-daily", text: "$11.11"
    assert_selector "#reflect-chart"
    shot "01-default"

    click_link "Last 3 months"
    assert_selector "#reflect-total", text: "$353.21"
    assert_selector "#reflect-monthly", text: "$176.60"
    assert_selector "#reflect-daily", text: "$5.79"
    shot "02-last-3-months"

    visit users_budget_reflect_path(@plan.public_id)
    # Native month inputs take keystrokes as month then year.
    find_field("Start month").send_keys("10", "2026")
    find_field("End month").send_keys("11", "2026")
    click_button "Apply"
    assert_selector "#reflect-total", text: "$353.21"

    find("#breakdown-categories summary").click
    within("#breakdown-categories") do
      click_button "Select None"
      find("input[value='#{@groceries.public_id}']").check
      click_button "Done"
    end
    assert_selector "#reflect-total", text: "$53.21"
    assert_selector "ul[aria-label='Chart legend'] li", count: 1
    shot "03-groceries-filter"

    click_link "Reset"
    assert_selector "#reflect-total", text: "$333.21"
    choose "Groups"
    click_button "Apply"
    assert_selector "table[aria-label='Spending by group']"
    assert_selector "tbody tr", text: /TEST Audit.*90\.0%/
    shot "04-groups"

    click_link "Test Needs"
    assert_selector "h3", text: "Transactions: Test Needs"
    assert_selector "table[aria-label='Transactions for Test Needs'] tbody tr", count: 3
    shot "05-drilldown"

    find("a", text: "Reset").send_keys(:enter)
    assert_selector "#reflect-total", text: "$333.21"
    assert_no_selector "h3"
  end

  # #64: the Dec 14 capture used Previous/Next on a single displayed month.
  test "clicks through the captured December November December spending windows" do
    travel_to Date.new(2026, 12, 14)
    plan = PlanLifecycle.create_plan(@user, name: "Breakdown month proof")
    cash = Account.open!(budget: plan, attributes: { "name" => "AUD Checking", "type" => "checking", "balance" => 1_000_000 })
    group = plan.category_groups.create!(name: "Spending examples")
    vacation = group.categories.create!(budget: plan, name: "Vacation")
    groceries = group.categories.create!(budget: plan, name: "Groceries")
    writer = TransactionWriter.new(plan)
    [ [ vacation, 40, 12 ], [ vacation, 60, 12 ], [ groceries, 25, 12 ], [ groceries, 15, 12 ], [ vacation, 30, 11 ] ].each do |cat, amount, month|
      writer.persist_new!(writer.build("account_id" => cash.public_id, "date" => Date.new(2026, month, 10).iso8601,
        "amount" => -1_000 * amount, "category_id" => cat.public_id))
    end
    knowledge = plan.reload.server_knowledge
    visit users_budget_reflect_path(plan.public_id)
    assert_selector "#reflect-total", exact_text: "$140.00"
    assert_selector "#reflect-daily", exact_text: "$4.52"
    shot "11-december-start"

    find("a[aria-label='Previous range']").click
    assert_selector "nav[aria-label='Spending month']", text: "Nov 2026"
    assert_selector "#reflect-total", exact_text: "$30.00"
    assert_selector "table[aria-label='Spending by category'] tbody tr", count: 1, text: /Vacation.*100\.0%/
    assert_no_link "Groceries"
    visit current_url
    assert_selector "#reflect-total", exact_text: "$30.00"
    shot "12-november-after-previous-and-reload"

    find("a[aria-label='Next range']").click
    assert_selector "nav[aria-label='Spending month']", text: "Dec 2026"
    assert_selector "#reflect-total", exact_text: "$140.00"
    assert_selector "table[aria-label='Spending by category'] tbody tr", count: 2
    assert_selector "tbody tr", text: /Vacation.*\$100\.00/
    assert_selector "tbody tr", text: /Groceries.*\$40\.00/
    assert_equal 830_000, cash.reload.balance
    assert_equal knowledge, plan.reload.server_knowledge
    shot "13-december-after-next"
  end

  test "closes the captured Vacation drilldown without resetting Spending Breakdown" do
    travel_to Date.new(2026, 12, 14)
    plan = PlanLifecycle.create_plan(@user, name: "Breakdown drill-close proof")
    cash = Account.open!(budget: plan, attributes: { "name" => "AUD Checking", "type" => "checking", "balance" => 1_000_000 })
    group = plan.category_groups.create!(name: "Spending examples")
    vacation = group.categories.create!(budget: plan, name: "Vacation")
    groceries = group.categories.create!(budget: plan, name: "Groceries")
    writer = TransactionWriter.new(plan)
    [ [ vacation, 40, 12 ], [ vacation, 60, 12 ], [ groceries, 25, 12 ], [ groceries, 15, 12 ], [ vacation, 30, 11 ] ].each do |category, amount, month|
      writer.persist_new!(writer.build("account_id" => cash.public_id, "date" => Date.new(2026, month, 10).iso8601,
        "amount" => -1_000 * amount, "category_id" => category.public_id, "payee_name" => category == vacation ? "AUD Store" : "AUD Grocer 2"))
    end
    options = { start: "2026-12", end: "2026-12", categories: [ vacation.public_id, groceries.public_id ], accounts: [ cash.public_id ], by: "categories" }
    path = users_budget_reflect_path(plan.public_id, **options)
    snapshot = -> { [ plan.reload.server_knowledge, cash.reload.balance, cash.transactions.order(:id).pluck(:id, :amount, :date, :deleted) ] }
    original = snapshot.call
    visit path
    assert_selector "#reflect-total", exact_text: "$140.00"
    assert_selector "#reflect-monthly", exact_text: "$140.00"
    assert_selector "#reflect-daily", exact_text: "$4.52"
    click_link "Vacation"
    assert_selector "h3", exact_text: "Transactions: Vacation"
    assert_selector "table[aria-label='Transactions for Vacation'] tbody tr", count: 2, text: "AUD Store"
    assert_selector "table[aria-label='Transactions for Vacation'] tbody tr", text: "$60.00"
    assert_no_selector "table[aria-label='Transactions for Vacation'] tbody tr", text: "AUD Grocer 2"
    find("table[aria-label='Transactions for Vacation']").execute_script("this.scrollIntoView({block: 'center'})")
    shot "14-vacation-open"
    find("a[aria-label='Close transactions for Vacation']", exact_text: "Close").click
    assert_no_selector "h3", exact_text: "Transactions: Vacation"
    assert_current_path path
    assert_selector "#reflect-total", exact_text: "$140.00"
    assert_selector "#reflect-monthly", exact_text: "$140.00"
    assert_selector "#reflect-daily", exact_text: "$4.52"
    assert_selector "table[aria-label='Spending by category'] tbody tr", count: 2
    assert_equal 830_000, cash.reload.balance
    assert_equal original, snapshot.call
    find("table[aria-label='Spending by category']").execute_script("this.scrollIntoView({block: 'center'})")
    shot "15-vacation-closed"
  end

  test "the Spending Breakdown drilldown uses the date format saved in Plan Settings" do
    cash = @plan.accounts.find_by!(name: "Cash")
    snapshot = -> { [ cash.reload.balance, cash.transactions.not_deleted.order(:id).pluck(:id, :date, :amount) ] }
    original = snapshot.call
    format_examples = [ [ "DD/MM/YYYY", "13/11/2026" ], [ "YYYY-MM-DD", "2026-11-13" ],
      [ "MM/DD/YYYY", "11/13/2026" ] ]

    format_examples.each_with_index do |(format, expected), index|
      visit settings_users_budget_path(@plan.public_id)
      select format, from: "Date format"
      click_button "Save settings"
      assert_text "Plan settings saved."
      assert_equal format, @plan.reload.date_format

      visit users_budget_reflect_path(@plan.public_id, start: "2026-11", end: "2026-11")
      click_link "Groceries"
      assert_selector "#reflect-total", exact_text: "$333.21"
      table = find("table[aria-label='Transactions for Groceries']")
      assert_selector "table[aria-label='Transactions for Groceries'] tbody tr", count: 3
      table.execute_script("this.scrollIntoView({block: 'center'})")
      save_screenshot("reflect-drill-date-#{index}.png")
      within table.find("tbody tr", text: "$13.21") do
        assert_selector 'td[data-label="Date"]', exact_text: expected
        assert_selector 'time[datetime="2026-11-13"]', exact_text: expected
        assert_selector 'td[data-label="Account"]', exact_text: "Cash"
        assert_selector 'td[data-label="Payee"]', exact_text: "Shop"
      end
      assert_equal original, snapshot.call
    end
  end

  test "empty range and phone width" do
    visit users_budget_reflect_path(@plan.public_id, start: "2026-01", end: "2026-01")
    assert_selector "[role=status]", text: "No spending in this range."
    assert_no_selector "#reflect-chart"
    shot "06-empty"
    page.driver.browser.manage.window.resize_to(390, 900)
    visit users_budget_reflect_path(@plan.public_id)
    assert_selector "#reflect-chart"
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1"), "page scrolls sideways at phone width"
    shot "07-phone"
    page.execute_script("document.querySelector('#reflect-chart').scrollIntoView()")
    shot "08-phone-chart"
    page.execute_script("document.querySelector('table[aria-label=\"Spending by category\"]').scrollIntoView()")
    shot "09-phone-table"
    visit users_budget_reflect_path(@plan.public_id, drill: @groceries.public_id)
    assert_selector "h3", text: "Transactions: Groceries"
    page.execute_script("document.querySelector('h3').scrollIntoView()")
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1"), "drilldown scrolls sideways at phone width"
    shot "10-phone-drilldown"
  end

  test "[engineering] refund category: charted spending and net total are labelled separately" do
    cash = @plan.accounts.find_by!(name: "Cash")
    returns = @plan.category_groups.create!(name: "Refund group").categories.create!(budget: @plan, name: "Returns")
    writer = TransactionWriter.new(@plan)
    add = lambda do |amount, date|
      writer.persist_new!(writer.build("account_id" => cash.public_id, "date" => date, "amount" => amount, "category_id" => returns.public_id, "payee_name" => "Shop"))
    end
    add.call(20_000, "2026-11-14")
    visit users_budget_reflect_path(@plan.public_id)
    assert_selector "#reflect-total", text: "$313.21"
    assert_selector ".reflect-donut__hole", text: "Spending excluding refunds"
    assert_selector "#reflect-refund-note"
    shot "11-mixed-refund"
    page.execute_script("document.querySelector('#reflect-refund-note').scrollIntoView()")
    add.call(400_000, "2026-11-15")
    visit users_budget_reflect_path(@plan.public_id)
    assert_selector ".reflect-donut__hole", text: "Spending excluding refunds"
    assert_selector "#reflect-refund-note"
    shot "12-net-negative-total"
    page.driver.browser.manage.window.resize_to(390, 900)
    visit users_budget_reflect_path(@plan.public_id)
    page.execute_script("document.querySelector('#reflect-chart').scrollIntoView()")
    assert page.evaluate_script("document.documentElement.scrollWidth <= window.innerWidth + 1"), "refund case scrolls sideways at phone width"
    shot "13-phone-net-negative"
  end

  test "[engineering] refunds netting total spending to zero: chart and signed table stay honest" do
    cash = @plan.accounts.find_by!(name: "Cash")
    returns = @plan.category_groups.create!(name: "Refund group").categories.create!(budget: @plan, name: "Returns")
    writer = TransactionWriter.new(@plan)
    writer.persist_new!(writer.build("account_id" => cash.public_id, "date" => "2026-11-14", "amount" => 333_210, "category_id" => returns.public_id, "payee_name" => "Shop"))
    visit users_budget_reflect_path(@plan.public_id)
    assert_selector "#reflect-total", text: "$0.00"
    assert_selector ".reflect-donut__hole", text: "Spending excluding refunds"
    assert_selector "#reflect-refund-note"
    shot "14-zero-net-total"
  end
end
