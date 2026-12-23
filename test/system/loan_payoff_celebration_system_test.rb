require "test_helper"
require "application_system_test_case"

# #66 LOAN-08 (#302) [reference, captured 2026-12-02]: paying a loan off to
# $0.00 through the Update Balance wizard (No -> $0 -> Difference review ->
# Changes review -> success -> Done) lands on the register with the payoff
# celebration banner; Let's Celebrate opens the modal with confetti; Not Now
# closes it and the banner stays gone. End-to-end only; the banner content
# assertions live in test/integration/loan_payoff_celebration_test.rb.
class LoanPayoffCelebrationSystemTest < ApplicationSystemTestCase
  setup do
    travel_to Date.new(2026, 12, 2)
    @user = users(:one)
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    @plan = @user.budgets.create!(name: "Household")
    group = @plan.category_groups.create!(name: "Wants")
    @cat = group.categories.create!(budget: @plan, name: "Car Cat")
    @loan = Account.open!(budget: @plan, attributes: { "name" => "TEST Auto Loan", "type" => "autoLoan", "balance" => -9_750_000 })
    @loan.update!(interest_rate: 6, minimum_payment: 300_000, paired_category: @cat)
    cash = Account.open!(budget: @plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 0 })
    payee = @plan.payees.create!(name: "Transfer")
    @plan.transactions.create!(account: @loan, payee: payee, transfer_account: cash, date: Date.new(2026, 11, 15),
      amount: 250_000, cleared: "cleared", approved: true).apply_amounts!(+1)
    @base = "/users/budgets/#{@plan.public_id}"
  end

  teardown { travel_back }

  test "the wizard paying a loan to $0 lands on the celebration; the modal opens and Not Now ends it [reference]" do
    visit users_budget_account_balance_update_path(@plan.public_id, @loan.public_id)
    click_button "No"
    fill_in "Current balance at your financial institution", with: "0"
    click_button "Next"
    assert_text "Difference"
    click_button "Next" # Difference review
    assert_text "Balance Adjustment"
    click_button "Next" # Changes review
    click_link "Done"

    assert_selector "h1", text: "TEST Auto Loan"
    assert_selector "[aria-label='Loan paid off']", text: "Another debt bites the dust."
    assert_text "This calls for confetti. We're loading the cannon."

    before = dismissal_snapshot
    click_on "Let's Celebrate"
    assert_selector "#dlg-celebrate[open]"
    within "#dlg-celebrate" do
      assert_text "Celebrate your Budgetify win!"
      assert_text "You paid off $250."
      assert_text "Make this moment a memory by sharing it."
      assert_no_text "Share Your Win"
      click_on "Not Now"
    end

    assert_selector "h1", text: "TEST Auto Loan"
    assert_no_selector "[aria-label='Loan paid off']"
    assert_persisted_dismissal(before)
  end

  test "DLG-07 backdrop does nothing, Escape keeps the prompt, and the modal Close icon dismisses it persistently" do
    open_payoff_register
    before = dismissal_snapshot
    click_on "Let's Celebrate"
    assert_selector "#dlg-celebrate[open]"
    point = page.evaluate_script(<<~JS)
      (() => { const r = document.getElementById('dlg-celebrate').getBoundingClientRect(); return [Math.floor(r.left / 2), Math.floor(r.top + r.height / 2)]; })()
    JS
    assert_operator point.first, :>, 0
    page.execute_script(<<~JS)
      document.addEventListener('click', (event) => window.celebrationBackdropClick = [event.isTrusted, event.target.id], {capture: true, once: true});
    JS
    page.driver.browser.action.move_to_location(*point).click.perform
    assert_equal [ true, "dlg-celebrate" ], page.evaluate_script("window.celebrationBackdropClick")
    assert_selector "#dlg-celebrate[open]"
    assert_equal before, dismissal_snapshot
    page.save_screenshot("/downloads/dlg71-loan-celebration-open.png") if ENV["CELEBRATION_DISMISSAL_PROOF"]

    page.send_keys :escape
    assert_no_selector "#dlg-celebrate[open]"
    assert_selector "button[data-dialog-id=dlg-celebrate]:focus"
    assert_selector "[aria-label='Loan paid off']"
    assert_equal before, dismissal_snapshot
    page.save_screenshot("/downloads/dlg71-loan-celebration-after-escape.png") if ENV["CELEBRATION_DISMISSAL_PROOF"]
    refresh
    assert_selector "[aria-label='Loan paid off']"
    assert_equal before, dismissal_snapshot

    click_on "Let's Celebrate"
    within("#dlg-celebrate[open]") { settled_click(:css, "button[aria-label=Close]", name: "Close celebration") }
    assert_persisted_dismissal(before)
    page.save_screenshot("/downloads/dlg71-loan-celebration-after-close.png") if ENV["CELEBRATION_DISMISSAL_PROOF"]
  end

  test "DLG-07 dismissing the payoff banner without opening the modal saves the same marker" do
    open_payoff_register
    before = dismissal_snapshot
    within("[aria-label='Loan paid off']") { settled_click(:css, "button[aria-label=Dismiss]", name: "Dismiss celebration banner") }
    assert_persisted_dismissal(before)
  end

  private
    def open_payoff_register
      @loan.adjust_balance!(0)
      visit users_budget_account_transactions_path(@plan.public_id, @loan.public_id)
      assert_selector "[aria-label='Loan paid off']"
      assert_selector "[data-controller~=confetti][data-dialog-ready]"
    end

    def dismissal_snapshot
      loan = @loan.reload
      { loan: loan.attributes.except("celebration_dismissed_at", "updated_at", "knowledge"),
        rows: @plan.transactions.order(:id).map(&:attributes), marker: loan.celebration_dismissed_at,
        cursor: @plan.reload.server_knowledge }
    end

    def assert_persisted_dismissal(before)
      assert_no_selector "#dlg-celebrate[open]"
      assert_no_selector "[aria-label='Loan paid off']"
      after = dismissal_snapshot
      assert_nil before.fetch(:marker)
      assert after.fetch(:marker).present?
      assert_operator after.fetch(:cursor), :>, before.fetch(:cursor)
      assert_equal before.except(:marker, :cursor), after.except(:marker, :cursor)
      refresh
      assert_no_selector "[aria-label='Loan paid off']"
      assert_equal after, dismissal_snapshot
    end
end
