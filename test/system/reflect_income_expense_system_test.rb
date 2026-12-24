require "application_system_test_case"

# Real browser run of Reflect > Income v Expense (#312). The plan is synthetic;
# the loan 300 is the [engineering] categorized transfer shape, not reference
# paired-category parity. Set PROOF_DIR to save screenshots of each state.
class ReflectIncomeExpenseSystemTest < ApplicationSystemTestCase
  setup do
    travel_to Date.new(2026, 12, 4)
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "IvE plan")
    writer = TransactionWriter.new(@plan)
    cash = Account.open!(budget: @plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 1_000_000 })
    loan = Account.open!(budget: @plan, attributes: { "name" => "Loan", "type" => "personalLoan", "balance" => -500_000 })
    needs = @plan.category_groups.create!(name: "Test Needs")
    audit = @plan.category_groups.create!(name: "TEST Audit")
    loan_cat = audit.categories.create!(budget: @plan, name: "Loan payment")
    groceries = needs.categories.create!(budget: @plan, name: "Groceries")
    @savings = Account.open!(budget: @plan, attributes: { "name" => "Savings", "type" => "savings", "balance" => 500_000 })
    @add = add = lambda do |amount, date, cat, transfer: nil, account: cash, payee: "Shop"|
      attrs = { "account_id" => account.public_id, "date" => date, "amount" => amount, "category_id" => cat&.public_id, "payee_name" => payee }
      attrs["transfer_account_id"] = loan.public_id if transfer
      writer.persist_new!(writer.build(attrs))
    end
    add.call(-300_000, "2026-11-10", loan_cat, transfer: true)
    add.call(-33_210, "2026-11-13", groceries)
    @groceries = groceries
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  teardown { travel_back }

  def shot(name)
    dir = ENV["PROOF_DIR"]
    return unless dir
    FileUtils.mkdir_p(dir)
    page.save_screenshot(File.join(dir, "#{name}.png"))
  end

  test "tab, sections, group collapse and the Export Report dialog" do
    visit users_budget_reflect_trends_path(@plan.public_id)
    within(".reflect-tabs") { click_link "Income v Expense" }
    assert_current_path users_budget_reflect_income_expense_path(@plan.public_id)
    assert_selector "h2", text: "Income v Expense"
    assert_selector "th", text: "NOV 2026"
    assert_selector "td", text: "All Income Sources"
    assert_selector "#ive-total-income td", text: "$0.00"
    assert_selector "summary", text: "TEST Audit"
    assert_selector "td", text: "Total TEST Audit"
    assert_selector "#ive-total-expenses td", text: "−$333.21"
    assert_selector "#ive-net-income td", text: "−$333.21"
    shot "01-income-expense"

    # A group block collapses with its triangle [reference]; default open is [unverified].
    assert_selector "td", text: "Loan payment"
    find("details.reflect-ive__group summary", text: "TEST Audit").click
    assert_no_selector "td", text: "Loan payment"
    shot "02-group-collapsed"
    find("details.reflect-ive__group summary", text: "TEST Audit").click
    assert_selector "td", text: "Loan payment"

    click_link "Export"
    assert_current_path users_budget_reflect_income_expense_export_path(@plan.public_id), ignore_query: true
    assert_selector "h1", text: "Export Report"
    assert_text "Your data is just that"
    shot "03-export-report"
    click_button "Export"
    assert_current_path users_budget_reflect_income_expense_export_path(@plan.public_id), ignore_query: true
  end

  test "expense groups and rows reflect the saved plan order after reload" do
    audit = @plan.category_groups.find_by!(name: "TEST Audit")
    needs = @plan.category_groups.find_by!(name: "Test Needs")
    loan = audit.categories.find_by!(name: "Loan payment")
    utilities = audit.categories.create!(budget: @plan, name: "Utilities")
    @add.call(-20_000, "2026-11-14", utilities)
    @add.call(-7_000, "2026-11-15", nil)
    assert PlanOrder.move(@plan, kind: "group", source: audit.public_id, before: needs.public_id, direction: nil)
    assert PlanOrder.move(@plan, kind: "category", source: utilities.public_id, before: loan.public_id, direction: nil)
    knowledge = @plan.reload.server_knowledge

    path = users_budget_reflect_income_expense_path(@plan.public_id)
    visit path
    visit path
    find("details.reflect-ive__section--income summary").click
    assert_selector "#ive-total-expenses td", text: "−$360.21"
    shot "07-saved-report-order"

    assert_equal [ "TEST Audit", "Uncategorized", "Test Needs" ], all("details.reflect-ive__group summary").map(&:text)
    within("table[aria-label='TEST Audit by month']") do
      assert_equal [ "Utilities", "Loan payment" ], all("tbody tr:not(.reflect-ive__total) td[data-label=Category]").map(&:text)
    end
    assert_equal knowledge, @plan.reload.server_knowledge
  end

  # #64 REPORT-07 [reference T]: a category's month cell opens the exact
  # transactions behind it (Savings, October 15, payee, 20).
  test "a Groceries month cell opens its transactions and Close returns to the report" do
    @add.call(-20_000, "2026-10-15", @groceries, account: @savings, payee: "Farm Stand")
    visit users_budget_reflect_income_expense_path(@plan.public_id)
    assert_selector "#ive-total-expenses td", text: "−$353.21"
    shot "04-before-drilldown"
    find("a[aria-label='Groceries, October 2026: −$20.00. Show transactions']").click
    within "#ive-drilldown" do
      assert_selector "h3", text: "Transactions: Groceries, October 2026"
      assert_selector "tbody tr", count: 1
      assert_selector "tbody tr", text: /10\/15\/2026\s*Savings\s*Farm Stand.*−\$20\.00/m
      assert_selector "#ive-drilldown-total", text: "−$20.00"
    end
    assert_selector "td.reflect-ive__cell--current a[aria-current='true']", text: "−$20.00"
    shot "05-drilldown-october"

    find("a[aria-label='Groceries, November 2026: −$33.21. Show transactions']").click
    within "#ive-drilldown" do
      assert_selector "h3", text: "Transactions: Groceries, November 2026"
      assert_selector "tbody tr", count: 1
      assert_selector "#ive-drilldown-total", text: "−$33.21"
    end
    shot "06-drilldown-november"

    # The drilldown lives in the URL, so it survives a reload.
    visit current_url
    assert_selector "#ive-drilldown h3", text: "Transactions: Groceries, November 2026"

    within("#ive-drilldown") { click_link "Close" }
    assert_no_selector "#ive-drilldown"
    assert_selector "#ive-total-expenses td", text: "−$353.21"
  end

  test "account Select None survives reload, date changes and export on both reports" do
    @add.call(-20_000, "2026-11-15", @groceries, account: @savings)
    visit users_budget_reflect_trends_path(@plan.public_id)
    { "trends" => "#trends-total", "income-expense" => "#ive-total-expenses" }.each do |id, total|
      picker = "##{id}-accounts"
      assert_selector "#{picker} summary", exact_text: "All Accounts"
      assert_selector total, text: "$353.21"
      find("#{picker} summary").click
      within(picker) do
        click_button "Select None"
        check "Savings"
        click_button "Done"
      end
      assert_selector "#{picker} summary", exact_text: "1 Selected Accounts"
      assert_selector total, text: "$20.00"
      shot "#{id}-savings"
      find("#{picker} summary").click
      within(picker) do
        click_button "Select None"
        shot "#{id}-staged"
        click_button "Cancel"
      end
      find("#{picker} summary").click
      within(picker) do
        assert_checked_field "Savings"
        click_button "Select None"
        click_button "Done"
      end
      assert_selector "#{picker} summary", exact_text: "0 Selected Accounts"
      page.refresh
      find(".reflect-range__menu summary").click
      click_link "Last 6 Months"
      assert_selector "##{id}-range-trigger", text: "Jul 2026"
      assert_selector "#{picker} summary", exact_text: "0 Selected Accounts"
      assert_selector total, text: "$0.00"
      assert_no_selector "a[aria-label*='Show transactions']"
      shot "#{id}-empty"
      click_link "Export"
      assert_selector "input[name=accounts_filtered][value='1']", visible: :all
      click_link "Cancel"
      assert_selector "#{picker} summary", exact_text: "0 Selected Accounts"
      find("#{picker} summary").click
      within(picker) do
        click_button "Select All"
        click_button "Done"
      end
      assert_selector "#{picker} summary", exact_text: "All Accounts"
      assert_selector total, text: "$353.21"
      shot "#{id}-restored"
      within(".reflect-tabs") { click_link "Income v Expense" } if id == "trends"
    end
  end
end
