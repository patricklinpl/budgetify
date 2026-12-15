require "application_system_test_case"

class RegisterRunningBalanceSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Running balance plan")
    @checking = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 1_000_000 })
    @checking.transactions.find_by!(opening_balance: true).update!(cleared: "reconciled")
    groceries = @plan.categories.find_by!(name: "Groceries")
    dining = @plan.categories.find_by!(name: "Dining out")
    writer = TransactionWriter.new(@plan)
    %w[Grocer Grocer Cafe Cafe Grocer Cafe].each_with_index do |name, i|
      writer.persist_new!(writer.build("account_id" => @checking.public_id, "date" => Date.current.iso8601,
        "payee_name" => name, "category_id" => (i.even? ? groceries : dining).public_id,
        "memo" => "memo#{i + 1}", "amount" => -(i + 1) * 10_000, "cleared" => "uncleared", "approved" => true))
    end
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  test "opt-in running balance matches the posted checking fixture and never writes" do
    baseline = snapshot
    visit register_path
    assert_no_selector 'td[data-label="Running Balance"]'
    click_link "This month", exact: true
    click_link "Show Reconciled", exact: true
    click_link "Show Running Balance"
    assert_selector 'td[data-label="Running Balance"] .money', count: 7
    assert_equal %w[$790.00 $850.00 $900.00 $940.00 $970.00 $990.00 $1,000.00], displayed_balances
    assert_equal %w[memo6 memo5 memo4 memo3 memo2 memo1], all('td[data-label="Memo"]').map(&:text).reject(&:blank?)
    assert_equal baseline, snapshot
    click_link "Hide Running Balance"
    assert_no_selector 'td[data-label="Running Balance"]'
    assert_equal baseline, snapshot
  end

  test "hidden posted rows still contribute, scheduled rows have no projected balance" do
    payee = @plan.payees.create!(name: "Future bill")
    @plan.scheduled_transactions.create!(account: @checking, payee: payee, amount: -17_500, frequency: "never",
      date_first: Date.current + 7, date_next: Date.current + 7)
    visit register_path
    click_link "Show Running Balance"
    assert_selector 'td[data-label="Running Balance"] .money', count: 6
    assert_equal %w[$790.00 $850.00 $900.00 $940.00 $970.00 $990.00], displayed_balances
    within(".data-table__row--scheduled") do
      assert_no_selector 'td[data-label="Running Balance"] .money'
    end
    assert_text "Running balances are shown for posted transactions only."
    fill_in "Search payee or flag", with: "Grocer"
    click_button "Search"
    assert_selector 'td[data-label="Running Balance"] .money', count: 3
    assert_equal %w[$850.00 $970.00 $990.00], displayed_balances
    click_link "Last month", exact: true
    assert_no_selector 'td[data-label="Running Balance"] .money'
    assert_link "Hide Running Balance"
  end

  test "Hide Amounts masks running balances before and after reload" do
    visit register_path
    click_link "Show Running Balance"
    assert_equal "$790.00", displayed_balances.first
    find("#plan-menu-trigger").click
    within("#plan-menu") { click_button "Hide Amounts" }
    within("#hide-amounts-dialog[open]") { click_button "Continue" }
    assert_selector 'td[data-label="Running Balance"] .money', exact_text: DataTableHelper::HIDDEN_AMOUNT, count: 6
    visit page.current_url
    assert_selector 'td[data-label="Running Balance"] .money', exact_text: DataTableHelper::HIDDEN_AMOUNT, count: 6
    find("#plan-menu-trigger").click
    within("#plan-menu") { click_button "Unhide Amounts" }
    assert_selector 'td[data-label="Running Balance"] .money', exact_text: "$790.00"
  ensure
    page.execute_script("window.localStorage.removeItem('budgetify.hideAmounts')")
  end

  test "a working balance without matching posted history shows no invented number" do
    @checking.update!(balance: 791_000)
    visit register_path(running_balance: "1")
    assert_text "Running balances are unavailable because the posted history doesn't match the working balance."
    assert_no_selector 'td[data-label="Running Balance"] .money'
  end

  test "a split counts once and the underlying milliunits survive currency rounding" do
    category = @plan.category_groups.first.categories.first
    writer = TransactionWriter.new(@plan)
    writer.persist_new!(writer.build("account_id" => @checking.public_id, "date" => Date.current.iso8601,
      "payee_name" => "Split Shop", "amount" => -1_234, "cleared" => "uncleared", "subtransactions" => [
        { "category_id" => category.public_id, "amount" => -234 }, { "category_id" => category.public_id, "amount" => -1_000 }
      ]))
    visit register_path(running_balance: "1")
    row = find("tr", text: "Split Shop")
    within(row) { assert_selector 'td[data-label="Running Balance"] .money', exact_text: "$788.77 (exact 788.766)" }
    assert_equal 788_766, @checking.reload.balance
  end

  test "a savings account does not offer the bounded checking-register toggle" do
    savings = @plan.accounts.create!(name: "Savings", type: "savings")
    visit users_budget_account_transactions_path(@plan.public_id, savings.public_id, running_balance: "1")
    assert_no_link "Show Running Balance"
    assert_no_link "Hide Running Balance"
    assert_no_selector 'td[data-label="Running Balance"]'
  end

  private
    def register_path(**params) = users_budget_account_transactions_path(@plan.public_id, @checking.public_id, **params)

    def displayed_balances = all('td[data-label="Running Balance"] .money').map(&:text)

    def snapshot = [ @checking.transactions.count, @checking.reload.balance, @plan.reload.knowledge ]
end
