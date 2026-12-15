require "application_system_test_case"

class AccountStarSystemTest < ApplicationSystemTestCase
  setup do
    user = users(:one)
    @plan = PlanLifecycle.create_plan(user, name: "Star shortcut plan")
    @savings = Account.open!(budget: @plan, attributes: { "name" => "Savings", "type" => "savings", "balance" => 45_000 })
    @checking = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => -278_210 })
    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  test "starring Savings creates a persistent shortcut without moving its money" do
    baseline = money_state
    visit savings_path
    within(".app-shell-sidebar") { assert_no_text "STARRED" }
    find('button[aria-label="Star Savings"]').click
    assert_text "Account starred."
    assert_starred
    visit savings_path
    assert_starred
    visit users_budget_path(@plan.public_id, account: @checking.public_id)
    within(sidebar_group("STARRED")) { click_link "Savings" }
    assert_current_path savings_path
    assert_selector "h1", exact_text: "Savings"
    assert_equal baseline, money_state

    find('button[aria-label="Unstar Savings"]').click
    assert_text "Account unstarred."
    visit savings_path
    within(".app-shell-sidebar") do
      assert_no_text "STARRED"
      assert_selector ".app-shell-account-name", exact_text: "Savings"
    end
    assert_equal baseline, money_state
  end

  test "starred balance and subtotal respect Hide Amounts" do
    @savings.update!(starred: true)
    visit savings_path
    assert_starred
    find("#plan-menu-trigger").click
    within("#plan-menu") { click_button "Hide Amounts" }
    within("#hide-amounts-dialog[open]") { click_button "Continue" }
    within(sidebar_group("STARRED")) do
      assert_selector ".money", exact_text: DataTableHelper::HIDDEN_AMOUNT, count: 2
      assert_no_text "$45.00"
      assert_link "Savings"
    end
  ensure
    page.execute_script("window.localStorage.removeItem('budgetify.hideAmounts')")
  end

  test "phone Accounts menu has a usable shortcut and one current account indicator" do
    @savings.update!(starred: true)
    page.driver.browser.manage.window.resize_to(430, 920)
    visit savings_path
    within(".app-shell-phone-accounts") do
      find("summary", text: "Accounts (Savings)").click
      assert_selector "p", exact_text: "STARRED"
      assert_selector "a[aria-current=page]", count: 1, text: "Savings"
      all("a", text: "Savings", count: 2).first.click
    end
    assert_current_path savings_path
    assert_selector "h1", exact_text: "Savings"
  end

  private
    def savings_path = users_budget_path(@plan.public_id, account: @savings.public_id)

    def money_state
      [ @plan.transactions.count, @savings.reload.balance, @checking.reload.balance,
        @savings.cleared_balance, @savings.uncleared_balance ]
    end

    def sidebar_group(name)
      find(".app-shell-sidebar .app-shell-account-group", text: /\b#{name}\b/)
    end

    def assert_starred
      within(sidebar_group("STARRED")) do
        assert_selector "summary .money", exact_text: "$45.00"
        assert_link "Savings", href: savings_path
      end
      within(sidebar_group("CASH")) do
        assert_selector "summary .money", exact_text: "-$233.21"
        assert_link "Savings", href: savings_path
      end
    end
end
