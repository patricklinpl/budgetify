require "test_helper"

# LOAN-02 (#66): the payoff simulator section on a loan's Edit page renders
# the reference numbers. [reference] oracle values observed in YNAB's own
# simulator (live 2026-11-30 and audit 2026-11-23): 10000 @ 6% pays off in
# Dec 2029 with 37 payments, $966.62 interest, $10,966.62 total at 300; at
# 400 the interest is $709.20, savings $257.42 and 10 months. Synthetic
# fixtures only.
class LoanPayoffSimulatorTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    travel_to Date.new(2026, 11, 30)
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = @user.budgets.create!(name: "Household")
    @base = "/users/budgets/#{@plan.public_id}"
    group = @plan.category_groups.create!(name: "Wants")
    @cat = group.categories.create!(budget: @plan, name: "Car Cat")
    post "#{@base}/accounts", params: { account: { name: "Car", type: "autoLoan", balance: "10000", rate: "6", payment: "300", pair: "existing", pair_category: @cat.public_id } }
    @loan = @plan.accounts.find_by!(name: "Car")
    @edit_path = "#{@base}/accounts/#{@loan.public_id}/edit"
  end

  teardown do
    travel_back
    Rails.cache.clear
  end

  test "the simulator shows the reference projection at the minimum payment" do
    get @edit_path
    assert_response :success
    assert_select "#loan-simulator" do
      assert_select "strong", text: "$300.00"
      assert_select "input#simulator_payment[value=?]", "$300.00"
      assert_select "[data-loan-simulator-target=payoffDate]", text: "Dec 2029"
      assert_select "[data-loan-simulator-target=paymentsRemaining]", text: "37"
      assert_select "[data-loan-simulator-target=comparisonHeading]", text: "Paying the minimum every month"
      assert_select "[data-loan-simulator-target=interestFigure]", text: "$966.62"
      assert_select "[data-loan-simulator-target=interestLabel]", text: "Interest Remaining"
      # [engineering] "3 years" is reference-verified at 36 payments; the
      # year/month boundary is unobserved, so 37 shows as months.
      assert_select "[data-loan-simulator-target=timeFigure]", text: "37 months"
      assert_select "[data-loan-simulator-target=timeLabel]", text: "Time Remaining"
      assert_select "[data-loan-simulator-target=remainingTotal]", text: "$10,966.62"
      assert_select "[data-loan-simulator-target=principalFigure]", text: "$10,000.00"
      assert_select "[data-loan-simulator-target=interestFigureTotal]", text: "$966.62"
      assert_select "button[data-loan-simulator-target=reset][hidden]"
    end
  end

  test "a paired debt payment target becomes the default monthly payment" do
    MonthlyTarget.set_debt!(@cat, 400_000, month: Date.new(2026, 11, 1))
    get @edit_path
    assert_response :success
    assert_select "#loan-simulator" do
      assert_select "input#simulator_payment[value=?]", "$400.00"
      assert_select ".field__hint", text: "$400.00 is your current monthly target."
      assert_select "[data-loan-simulator-target=payoffDate]", text: "Feb 2029"
      assert_select "[data-loan-simulator-target=paymentsRemaining]", text: "27"
      assert_select "[data-loan-simulator-target=comparisonHeading]", text: "Paying +$100.00 extra every month"
      assert_select "[data-loan-simulator-target=interestFigure]", text: "$257.42"
      assert_select "[data-loan-simulator-target=interestLabel]", text: "Interest Savings"
      assert_select "[data-loan-simulator-target=timeFigure]", text: "10 months"
      assert_select "[data-loan-simulator-target=timeLabel]", text: "Time Savings"
      assert_select "[data-loan-simulator-target=remainingTotal]", text: "$10,709.20"
      assert_select "[data-loan-simulator-target=interestFigureTotal]", text: "$709.20"
    end
  end

  test "non-loan and closed loans render no simulator" do
    cash = @plan.accounts.create!(name: "Cash", type: "cash")
    get "#{@base}/accounts/#{cash.public_id}/edit"
    assert_select "#loan-simulator", count: 0

    @loan.update!(closed: true)
    get @edit_path
    assert_select "#loan-simulator", count: 0
  end

  test "the simulator is read-only: visiting and rendering change nothing" do
    get @edit_path
    assert_response :success
    @loan.reload
    assert_equal(-10_000_000, @loan.balance)
    assert_equal 300_000, @loan.minimum_payment
    assert_equal 6, @loan.interest_rate
  end
end
