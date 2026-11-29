require "application_system_test_case"

# #59 DISPLAY-BARS-01 in a real browser. Progress Bars Off removes the inline
# target meter, its status text and the Overspent chip beside the name, and the
# rows compact; every amount is unchanged. Reload keeps Off (remembered in this
# browser). Progress Bars On restores them. Synthetic data.
# [reference] The behavior comes from the DISPLAY-BARS-01 spec text and a read-only
# check of the reference test account (Off hid the bars and the "more needed" and
# "Overspent" hints, amounts unchanged, reload kept Off). [engineering] The
# "Progress bars" checkbox above the grid is this app's own control.
class BudgetGridBarsSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Bars plan")
    @plan.categories.where(internal: false).update_all(deleted: true)
    @plan.category_groups.where(internal: false).update_all(deleted: true)
    account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    group = @plan.category_groups.create!(name: "Needs")
    short = group.categories.create!(budget: @plan, name: "Short fund", goal_type: "NEED", goal_cadence: 1, goal_target: 50_000)
    over = group.categories.create!(budget: @plan, name: "Over fund")
    MonthAssignment.set!(budget: @plan, category: short, month: Date.current.beginning_of_month, amount: 20_000, user: @user)
    writer = TransactionWriter.new(@plan)
    writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601, "amount" => -10_000,
      "payee_name" => "Shop", "category_id" => over.public_id, "cleared" => "uncleared"))
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    page.execute_script("window.localStorage.removeItem('budgetify.tableBars')")
    visit users_budget_path(@plan.public_id)
  end

  # Stimulus connects after load; clicking before that would skip the controller.
  def wait_for_controller
    page.document.synchronize do
      raise Capybara::ExpectationNotMet, "data-table not connected" unless page.evaluate_script(
        "!!window.Stimulus && !!window.Stimulus.getControllerForElementAndIdentifier(document.querySelector('[data-controller~=data-table]'), 'data-table')"
      )
    end
  end

  def amounts = all("td.data-table__money", visible: true).map(&:text)

  def row_height = page.evaluate_script("document.querySelector('tr.data-table__row').getBoundingClientRect().height")

  def overspent_chip = page.evaluate_script("getComputedStyle(document.querySelector('.budget-grid__label--overspent'), '::after').content")

  def assert_bars_shown
    assert_selector ".budget-grid__meter", visible: true
    assert_text "more needed this month"
    assert_equal '"Overspent"', overspent_chip
  end

  def assert_bars_hidden
    assert_no_selector ".budget-grid__meter", visible: true
    assert_no_text "more needed this month"
    assert_no_text "assigned of"
    assert_not_equal '"Overspent"', overspent_chip
  end

  test "Progress Bars Off compacts the rows without changing amounts, survives reload, and On restores" do
    wait_for_controller
    assert_bars_shown
    amounts_on = amounts
    height_on = all("tr.data-table__row", visible: true).sum { |tr| tr.native.rect.height }

    uncheck "Progress bars"
    assert_bars_hidden
    assert_equal amounts_on, amounts
    assert_operator all("tr.data-table__row", visible: true).sum { |tr| tr.native.rect.height }, :<, height_on

    visit users_budget_path(@plan.public_id)
    wait_for_controller
    assert_not find_field("Progress bars").checked?
    assert_bars_hidden
    assert_equal amounts_on, amounts

    check "Progress bars"
    assert_bars_shown
    assert_equal amounts_on, amounts
  end
end
