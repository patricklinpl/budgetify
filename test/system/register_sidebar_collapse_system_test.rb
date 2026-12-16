require "application_system_test_case"

# #65 NAV-01 [reference]: collapse produces an icon rail and a wider register
# with the same rows/totals; expand restores the labels.
class RegisterSidebarCollapseSystemTest < ApplicationSystemTestCase
  setup do
    user = users(:one)
    @plan = PlanLifecycle.create_plan(user, name: "Collapse plan")
    @account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    writer = TransactionWriter.new(@plan)
    @posted = writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601,
      "payee_name" => "Cafe", "memo" => "Posted purchase", "amount" => -12_000, "cleared" => "uncleared", "approved" => true))
    @posted.update!(flag_color: "red")
    @plan.scheduled_transactions.create!(account: @account, payee: @plan.payees.create!(name: "Future bill"),
      amount: -2_500, flag_color: "blue", frequency: "never", date_first: Date.current + 7, date_next: Date.current + 7)
    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    page.driver.browser.manage.window.resize_to(1280, 900)
  end

  test "collapse yields an icon rail and the same register; expand restores labels" do
    visit register_path
    assert_selector "td[data-label='Payee']", exact_text: "Cafe"
    totals = balance_line
    rows = register_rows
    main_before = main_left
    within(".app-shell-sidebar") { assert_text "Checking" }

    find("button.app-shell-collapse").click
    assert_selector ".app-shell.app-shell--collapsed"
    assert_selector "button[aria-label='Expand sidebar']"
    within(".app-shell-sidebar") { assert_no_text "Checking" }
    assert_equal totals, balance_line
    assert_equal rows, register_rows
    assert_operator main_left, :<, main_before

    visit page.current_url
    assert_selector ".app-shell.app-shell--collapsed"
    assert_equal totals, balance_line
    assert_equal rows, register_rows

    find("button.app-shell-collapse").click
    assert_no_selector ".app-shell--collapsed"
    within(".app-shell-sidebar") { assert_text "Checking" }
    assert_equal totals, balance_line
    assert_equal rows, register_rows
    assert_equal main_before, main_left
  end

  private
    def register_path = users_budget_account_transactions_path(@plan.public_id, @account.public_id)

    def balance_line = find(".shell-balance-summary").text

    def register_rows = all("table tbody tr").map { |row| row.all("td").map(&:text) }

    def main_left = page.evaluate_script("document.querySelector('.app-shell-main').getBoundingClientRect().left")
end
