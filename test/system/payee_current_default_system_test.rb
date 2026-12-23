require "application_system_test_case"

class PayeeCurrentDefaultSystemTest < ApplicationSystemTestCase
  # PAYEE-02: fixtures/undocumented/payees/auto_categorize/*.json
  test "AUD Store keeps its Vacation default after an uncategorized outflow while disabled" do
    user = users(:one)
    @plan = PlanLifecycle.create_plan(user, name: "Payee history")
    @checking = Account.open!(budget: @plan, attributes: { "name" => "AUD Checking", "type" => "checking", "balance" => 991_040 })
    @vacation = @plan.categories.find_by!(name: "Vacation")
    writer = TransactionWriter.new(@plan)
    writer.persist_new!(writer.build("account_id" => @checking.public_id, "date" => Date.current.iso8601,
      "payee_name" => "AUD Store", "category_id" => @vacation.public_id, "amount" => -1_000, "cleared" => "cleared"))
    @store = @plan.payees.find_by!(name: "AUD Store")
    assert_equal 990_040, @checking.reload.balance

    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path

    show_suggestions("On")
    capture("enabled")
    assert_text "Current default category: Wants: Vacation"
    click_button "Do not auto-categorize"
    assert_text "Category suggestions for new manual transactions are off for AUD Store."
    show_suggestions("Off")
    assert_text "Manually select the category"
    assert_no_text "Current default category"
    capture("disabled")
    enter_outflow(nil, "uncategorized")
    assert_equal 989_040, @checking.reload.balance
    assert_equal(-1_000, activity)

    show_suggestions("Off")
    click_button "Turn on category suggestions"
    assert_text "Category suggestions for new manual transactions are on for AUD Store."
    show_suggestions("On")
    assert_text "last 3 transactions"
    assert_text "Current default category: Wants: Vacation"
    capture("restored")
    enter_outflow(@vacation, "categorized")
    assert_equal 988_040, @checking.reload.balance
    assert_equal(-2_000, activity)
    assert @store.reload.manual_category_suggestions?
  end

  private
    def show_suggestions(state)
      visit users_budget_payees_path(@plan.public_id)
      within("#payee-#{@store.public_id}") do
        find("summary", text: "Category suggestions for manual transactions: #{state}").click
      end
    end

    def enter_outflow(category, name)
      visit new_users_budget_account_transaction_path(@plan.public_id, @checking.public_id)
      assert_selector "[data-field-ready=true]", minimum: 2
      fill_in "Payee", with: @store.name
      find_field("Payee").send_keys(:tab)
      assert_select "Category", selected: category&.name || "No category"
      fill_in "Outflow", with: "1.00"
      capture("#{name}-form")
      click_button "Save", exact: true
      assert_text "Transaction saved."
      visit users_budget_account_transactions_path(@plan.public_id, @checking.public_id)
      assert_text @store.name
      row = @checking.transactions.not_deleted.where(payee: @store).order(:id).last
      assert_equal(-1_000, row.amount)
      category ? assert_equal(category.id, row.category_id) : assert_nil(row.category_id)
      capture("#{name}-saved")
    end

    def activity
      @vacation.month_categories.find_by!(month: Date.current.beginning_of_month).activity
    end

    def capture(name)
      save_screenshot(File.join(ENV.fetch("PAYEE_DEFAULT_PROOF"), "#{name}.png")) if ENV["PAYEE_DEFAULT_PROOF"]
    end
end
