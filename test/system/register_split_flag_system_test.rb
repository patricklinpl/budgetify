require "application_system_test_case"

class RegisterSplitFlagSystemTest < ApplicationSystemTestCase
  test "Blue and Clear change only the selected posted split parent's flag" do
    user = users(:one)
    plan = PlanLifecycle.create_plan(user, name: "Split flag plan")
    account = Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    group = plan.category_groups.create!(name: "Everyday")
    groceries = group.categories.create!(budget: plan, name: "Groceries")
    supplies = group.categories.create!(budget: plan, name: "Household supplies")
    writer = TransactionWriter.new(plan)
    split = writer.persist_new!(writer.build("date" => Date.current.iso8601, "amount" => -30_000,
      "account_id" => account.public_id, "payee_name" => "Market", "cleared" => "uncleared", "approved" => true,
      "subtransactions" => [
        { "amount" => -12_000, "category_id" => groceries.public_id, "memo" => "Food" },
        { "amount" => -18_000, "category_id" => supplies.public_id, "memo" => "Soap" }
      ]))
    assert_equal [ -12_000, -18_000 ], split.sub_transactions.order(:id).pluck(:amount)
    children = split.sub_transactions.order(:id).map(&:attributes)
    assert_equal 70_000, account.reload.balance

    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    register = users_budget_account_transactions_path(plan.public_id, account.public_id)
    visit register
    totals = find(".shell-balance-summary").text
    assert_includes totals, "$70.00"
    assert_split_row_unflagged
    select_split_and_open_flag_menu
    within("[role=menu][aria-label=Flag]") do
      assert_no_selector '[role=menuitem][value="flag:none"]', text: "Clear"
      find("[role=menuitemradio][data-flag-color=blue]").click
    end
    assert_text "1 transaction flagged."
    within(split_row) do
      assert_selector "svg.register-flag--blue[aria-label=Blue]"
      assert_selector "td[data-label=Outflow]", exact_text: "$30.00"
    end
    assert_equal "blue", split.reload.flag_color
    assert_equal children, split.sub_transactions.order(:id).map(&:attributes)
    assert_equal totals, find(".shell-balance-summary").text

    visit register
    assert_selector "svg.register-flag--blue[aria-label=Blue]"
    select_split_and_open_flag_menu
    within("[role=menu][aria-label=Flag]") do
      assert_selector "[role=menuitemradio][data-flag-color=blue][aria-checked=true]"
      find('[role=menuitem][value="flag:none"]', text: "Clear").click
    end
    assert_text "1 transaction unflagged."
    assert_split_row_unflagged
    visit register
    assert_split_row_unflagged
    assert_nil split.reload.flag_color
    assert_equal(-30_000, split.amount)
    assert_equal children, split.sub_transactions.order(:id).map(&:attributes)
    assert_equal 70_000, account.reload.balance
    assert_equal totals, find(".shell-balance-summary").text
  end

  private
    def split_row = find("tbody tr", text: /Market/)

    def select_split_and_open_flag_menu
      within(split_row) { find("input[data-selection-target=row]").click }
      click_button "Flag"
    end

    def assert_split_row_unflagged
      within(split_row) do
        assert_selector "svg.register-flag--none"
        assert_selector "td[data-label=Outflow]", exact_text: "$30.00"
      end
    end
end
