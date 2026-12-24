require "application_system_test_case"

# #66 LOAN-02: the payoff simulator in a real browser, normal user
# interaction only. [reference] oracle values observed in YNAB's own
# simulator (audit 2026-11-23): at 300 Dec 2029 / 37 payments / interest
# $966.62 / total $10,966.62; at 400 Feb 2029 / interest $709.20 / savings
# $257.42 / 10 months saved; "Reset all changes" preserves the original
# minimum and debt and nothing persists. Synthetic data; the date is frozen so the
# payoff months are deterministic.
class LoanPayoffSimulatorSystemTest < ApplicationSystemTestCase
  setup do
    travel_to Date.new(2026, 11, 30)
    @user = users(:one)
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    @plan = @user.budgets.create!(name: "Pay plan")
    group = @plan.category_groups.create!(name: "Wants")
    @cat = group.categories.create!(budget: @plan, name: "Car Cat")
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Car", "type" => "autoLoan", "balance" => -10_000_000 })
    @loan.update!(interest_rate: 6, minimum_payment: 300_000, paired_category: @cat)
  end

  teardown { travel_back }

  test "one pointer click closes or resets a pending month without shifting the action" do
    @loan.adjust_balance!(-9_750_000)
    MonthlyTarget.set_debt!(@cat, 400_000, month: Date.current.beginning_of_month)
    path = edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    # Use exactly one WebDriver pointer sequence. No Capybara click retry.
    click_once = ->(element) { page.driver.browser.action.move_to(element.native).click.perform }

    cases = [
      [ nil, [ "d" ], "2029-12" ],
      [ nil, [ :right, "203" ], "0203-02" ],
      [ nil, [ :right, "2025" ], "2025-02" ],
      [ "9749.99", [ :right, "2029" ], "2029-12" ]
    ]
    cases.each do |extra, keys, pending_month|
      visit path
      find("#simulator_extra").set(extra).send_keys(:tab) if extra
      find_field("Payoff month").send_keys(*keys)
      assert_field "Payoff month", with: pending_month
      assert_field "Monthly Payment", with: "$400.00"
      click_once.call(find("#loan-simulator a", text: "Close"))
      assert_current_path users_budget_account_transactions_path(@plan.public_id, @loan.public_id)
    end

    visit path
    find("#simulator_extra").set("1").send_keys(:tab)
    find_field("Payoff month").send_keys("d")
    click_once.call(find_button("Reset all changes"))
    assert_field "simulator_extra", with: ""
    assert_field "Payoff month", with: "2029-02"
    assert_no_button "Reset all changes"
    find_field("Payoff month").send_keys("d")
    click_once.call(find("#simulator_payment"))
    assert_selector "#simulator_payment:focus"
    assert_field "Monthly Payment", with: "289.30"
    assert_equal 400_000, @cat.reload.goal_target
    assert_equal(-9_750_000, @loan.reload.balance)
  end

  test "segmented payoff month edits keep the typed year until Enter or blur" do
    visit edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    within "#loan-simulator" do
      month = find_field("Payoff month")
      month.send_keys("s", :right, "203")
      assert_field "Payoff month", with: "0203-09"
      assert_selector "#simulator_month_error[hidden]", visible: :all
      assert_selector "[data-loan-simulator-target=reset][hidden]", visible: :all
      month.send_keys("0")
      assert_field "Payoff month", with: "2030-09"
      assert_field "Monthly Payment", with: "$300.00"
      month.send_keys(:enter)
      assert_text "Payoff Date Sep 2030"
      click_button "Reset all changes"

      find("#simulator_extra").set("9999.99").send_keys(:tab)
      month.send_keys(:right, "2029")
      assert_field "Payoff month", with: "2029-12"
      assert_field "Monthly Payment", with: "$300.00"
      find("h2").click
      assert_field "Monthly Payment", with: "0.01"
      assert_field "Payoff month", with: "2026-12"
      assert_text "Remaining to Pay $10,000.00"
    end
  end

  test "first render and reset use actual principal and interest around the final installment" do
    # [engineering] The final amount due is $100.50 at 6%, excluding escrow.
    [ [ 6, 100_490, 0, "$100.50", "$100.45" ],
      [ 6, 100_500, 0, "$100.50", "$100.45" ],
      [ 6, 300_000, 0, "$100.50", "$100.45" ],
      [ 0, 300_000, 0, "$100.00", "$100.00" ],
      [ 6, 320_000, 20_000, "$100.50", "$100.45" ] ].each_with_index do |(rate, minimum, escrow, total, edited), index|
      type = escrow.positive? ? "mortgage" : "personalLoan"
      loan = Account.open!(budget: @plan, attributes: { "name" => "Final #{index}", "type" => type, "balance" => -100_000 })
      loan.update!(interest_rate: rate, minimum_payment: minimum, escrow: escrow)
      visit edit_users_budget_account_path(@plan.public_id, loan.public_id)
      within "#loan-simulator" do
        assert_text "Remaining to Pay #{total}"
        find("#simulator_extra").set("10").send_keys(:tab)
        assert_button "Reset all changes"
        assert_text "Remaining to Pay #{edited}"
        click_button "Reset all changes"
        assert_text "Remaining to Pay #{total}"
        assert_field "simulator_extra", with: ""
      end
      assert_equal(-100_000, loan.reload.balance)
    end
  end

  test "an immediate payoff caps surplus and leaves no scheduled payoff month [engineering]" do
    visit edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    within "#loan-simulator" do
      %w[10000 10001].each do |amount|
        find("#simulator_extra").set(amount).send_keys(:tab)
        assert_text "Payoff Date Nov 2026"
        assert_field "Payoff month", with: ""
        assert_no_selector "#simulator_month:invalid"
        find_field("Payoff month").send_keys("d", :right, "2029", :enter)
        assert_text "The one-time extra covers the entire balance."
        assert_field "Monthly Payment", with: "$300.00"
        assert_field "Payoff month", with: ""
        assert_text "0 payments remaining"
        assert_text "Remaining to Pay $10,000.00"
        assert_text "Interest $0.00"
        assert_no_text "below your required minimum"
        assert_no_text "can't estimate"
        click_button "Reset all changes"
        assert_field "Payoff month", with: "2029-12"
      end
      find("#simulator_extra").set("9999.99").send_keys(:tab)
      assert_text "1 payments remaining"
      assert_field "Payoff month", with: "2026-12"
      assert_text "Remaining to Pay $10,000.00"
    end
    page.refresh
    assert_field "simulator_extra", with: ""
    assert_equal(-10_000_000, @loan.reload.balance)
    assert_equal 1, @loan.transactions.not_deleted.count
  end

  test "a mortgage payoff includes escrow until the extra covers principal [engineering]" do
    home = Account.open!(budget: @plan, attributes: { "name" => "Home", "type" => "mortgage", "balance" => -1_000_000 })
    home.update!(interest_rate: 0, minimum_payment: 120_000, escrow: 20_000)
    visit edit_users_budget_account_path(@plan.public_id, home.public_id)
    within "#loan-simulator" do
      find_field("Payoff month").send_keys("d", :enter)
      assert_field "Monthly Payment", with: "96.93"
      find("#simulator_extra").set("1000").send_keys(:tab)
      assert_text "0 payments remaining"
      assert_no_text "below your required minimum"
      assert_text "Remaining to Pay $1,000.00"
      click_button "Reset all changes"
      assert_field "Monthly Payment", with: "$120.00"
    end
    assert_equal(-1_000_000, home.reload.balance)
    assert_equal 20_000, home.escrow
  end

  test "choosing December previews the below-minimum payment without changing the loan or target" do
    @loan.adjust_balance!(-9_750_000)
    MonthlyTarget.set_debt!(@cat, 400_000, month: Date.current.beginning_of_month)
    path = edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    visit path
    within "#loan-simulator" do
      assert_field "Payoff month", with: "2029-02"
      assert_field "Monthly Payment", with: "$400.00"
      find_field("Payoff month").send_keys("d", :enter)
      assert_field "Monthly Payment", with: "289.30"
      assert_text "Payoff Date Dec 2029"
      assert_text "below your required minimum of $300.00"
      assert_text "$37.32 Additional Interest"
      assert_text "1 month Additional Time"
      assert_text "Remaining to Pay $10,703.94"
      assert_text "Principal $9,750.00"
      assert_text "Interest $953.94"
      click_button "Reset all changes"
      assert_field "Monthly Payment", with: "$400.00"
      assert_field "Payoff month", with: "2029-02"
      assert_no_text "below your required minimum"
      find_field("Payoff month").send_keys("d", :enter)
      assert_text "$37.32 Additional Interest"
      click_link "Close"
    end

    assert_current_path users_budget_account_transactions_path(@plan.public_id, @loan.public_id)
    visit path
    page.refresh
    assert_field "Monthly Payment", with: "$400.00"
    assert_field "Payoff month", with: "2029-02"
    assert_equal(-9_750_000, @loan.reload.balance)
    assert_equal 300_000, @loan.minimum_payment
    assert_equal 400_000, @cat.reload.goal_target
    assert_nil @cat.goal_target_date
    assert_equal 2, @loan.transactions.not_deleted.count
  end

  test "simulating a higher payment recomputes the projection and Reset all changes restores the defaults" do
    visit edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    page.execute_script("document.querySelector('#loan-simulator').scrollIntoView({ block: 'center' })")

    # default is the required minimum (no paired target): the audit's 300 figures
    within "#loan-simulator" do
      assert_text "$300.00 Required Minimum Payment"
      assert_field "Monthly Payment", with: "$300.00"
      assert_text "Dec 2029"
      assert_text "You have 37 payments remaining on your loan."
      assert_text "Paying the minimum every month"
      assert_text "$966.62 Interest Remaining"
      assert_text "37 months Time Remaining"
      assert_text "Remaining to Pay $10,966.62"
      assert_text "Principal $10,000.00"
      assert_no_button "Reset all changes"
    end
    save_screenshot("c2_simulator_default.png")

    # the audit's 400 figures
    fill_in "Monthly Payment", with: "400"
    find("#simulator_payment").send_keys(:enter)
    within "#loan-simulator" do
      assert_text "Feb 2029"
      assert_text "You have 27 payments remaining on your loan."
      assert_text "Paying +$100.00 extra every month"
      assert_text "$257.42 Interest Savings"
      assert_text "10 months Time Savings"
      assert_text "Your original payoff date is Dec 2029"
      assert_text "Remaining to Pay $10,709.20"
      assert_text "Interest $709.20"
      assert_button "Reset all changes"
    end
    save_screenshot("c2_simulator_at_400.png")

    click_button "Reset all changes"
    within "#loan-simulator" do
      assert_field "Monthly Payment", with: "$300.00"
      assert_text "Dec 2029"
      assert_text "Paying the minimum every month"
      assert_text "$966.62 Interest Remaining"
      assert_no_text "Your original payoff date"
      assert_no_button "Reset all changes"
    end
    save_screenshot("c2_simulator_reset.png")

    # nothing persists: a reload shows the same defaults and the loan is untouched
    visit edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    within "#loan-simulator" do
      assert_field "Monthly Payment", with: "$300.00"
      assert_text "$966.62 Interest Remaining"
    end
    @loan.reload
    assert_equal(-10_000_000, @loan.balance)
    assert_equal 300_000, @loan.minimum_payment
    assert_equal 6, @loan.interest_rate
    assert_equal 1, @loan.transactions.not_deleted.count
  end

  test "invalid simulator money keeps the previous estimate and Reset restores valid inputs" do
    visit edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    page.execute_script("document.querySelector('#loan-simulator').scrollIntoView({ block: 'center' })")

    within "#loan-simulator" do
      assert_text "Dec 2029"
      assert_text "Remaining to Pay $10,966.62"
      payment = find_field("Monthly Payment")
      payment.set("4O0")
      payment.send_keys(:enter)
      page.execute_script("document.querySelector('#loan-simulator').scrollIntoView({ block: 'center' })")
      save_screenshot("c2_simulator_invalid_payment.png")
      assert_text "Dec 2029"
      assert_text "Remaining to Pay $10,966.62"
      assert_field "Monthly Payment", with: "4O0"
      assert_selector "#simulator_payment[aria-invalid=true]"
      assert_text "Enter a nonnegative amount"
      assert_button "Reset all changes"

      payment.set("$400.00")
      payment.send_keys(:enter)
      assert_no_selector "#simulator_payment[aria-invalid=true]"
      assert_text "Feb 2029"
      assert_text "Remaining to Pay $10,709.20"
      extra = find_field("simulator_extra")
      extra.set("1O0")
      find("#simulator_payment").click
      assert_selector "#simulator_extra[aria-invalid=true]"
      assert_field("simulator_extra", with: "1O0")
      assert_text "Feb 2029"
      assert_text "Remaining to Pay $10,709.20"

      page.execute_script("document.querySelector('#loan-simulator').scrollIntoView({ block: 'center' })")
      save_screenshot("c2_simulator_invalid_extra.png")

      click_button "Reset all changes"
      assert_field "Monthly Payment", with: "$300.00"
      assert_field("simulator_extra", with: "")
      assert_no_selector "[aria-invalid=true]"
      assert_text "Remaining to Pay $10,966.62"
      assert_no_button "Reset all changes"
      save_screenshot("c2_simulator_invalid_reset.png")
    end
    assert_equal [ -10_000_000, 300_000, 1 ], [ @loan.reload.balance, @loan.minimum_payment, @loan.transactions.not_deleted.count ]
  end

  # [engineering] at a 0% rate the exact interest is 0: the never state
  # still can't estimate a payoff date, but the "increase your debt by
  # $0.01" note would be nonsense (the debt never grows), so it stays
  # hidden.
  test "at a zero rate the never state shows no debt-increase note [engineering]" do
    @loan.update!(interest_rate: 0)
    visit edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    page.execute_script("document.querySelector('#loan-simulator').scrollIntoView({ block: 'center' })")
    within "#loan-simulator" do
      fill_in "Monthly Payment", with: "0"
      find("#simulator_payment").send_keys(:enter)
      assert_text "We can't estimate a payoff date for this payment amount."
      assert_no_text "increase your debt by"
      assert_no_text "$0.01"
    end
    save_screenshot("z_zero_rate_never_state.png")
  end
end
