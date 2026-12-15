require "application_system_test_case"

class RegisterSelectedTotalSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Selection total plan")
    @account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 1_000_000 })
    @writer = TransactionWriter.new(@plan)
    post_amount "Grocer", -60_000
    post_amount "Cafe", -50_000
    post_amount "Refund", 7_000
    payee = @plan.payees.create!(name: "Future bill")
    @plan.scheduled_transactions.create!(account: @account, payee: payee, amount: -17_500, frequency: "never",
      date_first: Date.current + 7, date_next: Date.current + 7)
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  test "two posted outflows show their signed total; adding any unsupported row never shows a partial total" do
    visit register_path
    assert_no_selector ".register-selection-bar"
    select_row "Grocer"
    assert_total 1, "-$60.00"
    select_row "Cafe"
    assert_total 2, "-$110.00"
    select_row "Refund"
    assert_count_only "3 Transactions"
    select_row "Refund"
    assert_total 2, "-$110.00"
    select_row "Future bill"
    assert_count_only "3 Transactions"
    select_row "Grocer"
    select_row "Cafe"
    assert_count_only "1 Transaction"
    select_row "Future bill"
    assert_no_selector ".register-selection-bar"
  end

  test "Hide Amounts masks a selected total immediately and doesn't write one into the DOM while hidden" do
    visit register_path
    select_row "Grocer"
    select_row "Cafe"
    assert_total 2, "-$110.00"
    find("#plan-menu-trigger").click
    within("#plan-menu") { click_button "Hide Amounts" }
    within("#hide-amounts-dialog[open]") { click_button "Continue" }
    assert_masked_total 2

    select_row "Cafe"
    assert_masked_total 1
    visit register_path
    select_row "Grocer"
    select_row "Cafe"
    assert_masked_total 2

    find("#plan-menu-trigger").click
    within("#plan-menu") { click_button "Unhide Amounts" }
    assert_total 2, "-$110.00"
  ensure
    page.execute_script("window.localStorage.removeItem('budgetify.hideAmounts')")
  end

  test "sums integer milliunits then rounds and uses the plan's suffix and grouping" do
    @plan.update!(currency_format: CurrencyFormat.default.storage_json.merge(
      "iso_code" => "EUR", "symbol_first" => false, "currency_symbol" => "€", "decimal_separator" => ",",
      "group_separator" => " ", "group_style" => "indian"
    ))
    post_amount "Exact first", -12_345_652
    post_amount "Exact second", -123_430_003
    visit register_path
    select_row "Exact first"
    select_row "Exact second"
    assert_total 2, @plan.currency_format.format_milliunits(-135_775_655)
    assert_total 2, "-1 35 775,66€"
  end

  private
    def register_path = users_budget_account_transactions_path(@plan.public_id, @account.public_id)

    def post_amount(payee, amount)
      @writer.persist_new!(@writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601,
        "payee_name" => payee, "amount" => amount, "cleared" => "uncleared"))
    end

    def select_row(payee)
      find("input[data-selection-target=row][aria-label$=' #{payee}']").click
    end

    def assert_total(count, amount)
      assert_selector ".register-selection-bar [data-selection-target=count]", exact_text: "Selected Total (#{count})"
      assert_selector ".register-selection-bar__total-amount", exact_text: amount
      assert_no_selector ".register-selection-bar__masked-total"
    end

    def assert_count_only(label)
      assert_selector ".register-selection-bar [data-selection-target=count]", exact_text: label
      assert_no_selector "[data-selection-target=total]"
    end

    def assert_masked_total(count)
      assert_selector "html[data-hide-amounts=on]"
      assert_selector ".register-selection-bar [data-selection-target=count]", exact_text: "Selected Total (#{count})"
      assert_selector ".register-selection-bar__masked-total", exact_text: DataTableHelper::HIDDEN_AMOUNT
      assert_no_selector ".register-selection-bar__total-amount"
      assert_equal "", find(".register-selection-bar__total-amount", visible: :all).evaluate_script("this.textContent")
    end
end
