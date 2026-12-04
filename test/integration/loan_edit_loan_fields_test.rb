require "test_helper"

# #66 LOAN-08 Slice C1: Edit Account exposes the loan's interest rate,
# minimum monthly payment and (mortgages only) monthly escrow or fee amount.
# [reference] tags cite the 2026-12-01 capture (/tmp/loan08_reference.md
# section 3): the edits apply with no options dialog and the dashboard
# recomputes. Synthetic fixtures only.
class LoanEditLoanFieldsTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    travel_to Date.new(2026, 12, 1)
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = @user.budgets.create!(name: "Household")
    @base = "/users/budgets/#{@plan.public_id}"
    group = @plan.category_groups.create!(name: "Wants")
    @cat = group.categories.create!(budget: @plan, name: "Car Cat")
    post "#{@base}/accounts", params: { account: { name: "Car", type: "autoLoan", balance: "9750", rate: "6", payment: "300", pair: "existing", pair_category: @cat.public_id } }
    @loan = @plan.accounts.find_by!(name: "Car")
    # The reference loan was opened 2026-11-23: back-date the opening row so
    # the simulator anchors its first payment to December, as captured.
    @loan.transactions.update_all(date: Date.new(2026, 11, 23))
    @edit_path = "#{@base}/accounts/#{@loan.public_id}/edit"
    MonthlyTarget.set_debt!(@cat, 400_000, month: Date.new(2026, 12, 1))
  end

  teardown do
    travel_back
    Rails.cache.clear
  end

  def patch_loan(**fields)
    patch "#{@base}/accounts/#{@loan.public_id}", params: { account: { name: @loan.name, note: "", rate: "6", payment: "300" }.merge(fields) }
  end

  # the escrow field now always renders so the dialog can reveal it without
  # a reload [engineering]; hidden+disabled keeps it out of the page and the
  # submission for non-mortgage types, matching YNAB's mortgage-only field
  # [reference].
  test "the edit form prefills the loan fields; the escrow field stays hidden for non-mortgage [reference]" do
    get @edit_path
    assert_response :success
    assert_select "input#account_rate[value=?]", "6"
    assert_select "input#account_payment[value=?]", "300.00"
    assert_select "div[data-escrow-gate-target=escrow][hidden] input#account_escrow[disabled]", 1

    post "#{@base}/accounts", params: { account: { name: "Home", type: "mortgage", balance: "1000", rate: "5", payment: "100", escrow_choice: "yes", escrow: "20", pair: "none" } }
    mortgage = @plan.accounts.find_by!(name: "Home")
    get "#{@base}/accounts/#{mortgage.public_id}/edit"
    assert_response :success
    assert_select "input#account_rate[value=?]", "5"
    assert_select "input#account_payment[value=?]", "100.00"
    assert_select "input#account_escrow[value=?]", "20.00"
  end

  test "saving new rate and minimum recomputes the payoff figures [reference]" do
    get @edit_path
    # Reference baseline at 6% / $300 minimum / $400 paired target: the
    # paired-target line reads $243.34 interest savings, 9 months sooner.
    assert_select "[data-loan-simulator-target=payoffDate]", text: "Feb 2029"
    assert_select "[data-loan-simulator-target=interestFigure]", text: "$243.34"
    assert_select "[data-loan-simulator-target=timeFigure]", text: "9 months"

    patch_loan(rate: "7", payment: "350")
    assert_response :redirect
    assert_equal BigDecimal("7"), @loan.reload.interest_rate
    assert_equal 350_000, @loan.minimum_payment

    # [reference] after the same edits in YNAB the Payoff Date tracked the
    # paired $400 target and stayed Feb 2029, and the savings gap was 4
    # months. The savings figure is the difference of the per-plan-rounded
    # interests ($921.04 - $797.43 = $123.61), exactly the captured value.
    get @edit_path
    assert_select "[data-loan-simulator-target=payoffDate]", text: "Feb 2029"
    assert_select "[data-loan-simulator-target=interestFigure]", text: "$123.61"
    assert_select "[data-loan-simulator-target=timeFigure]", text: "4 months"
  end

  test "a below-interest paired target gates the simulator's payable block on first paint (#254) [engineering]" do
    # #254 item 2: the first paint must gate the payoff date and show the
    # never-note, not correct only after a browser recalculate.
    MonthlyTarget.set_debt!(@cat, 40_000, month: Date.new(2026, 12, 1))
    get @edit_path
    assert_response :success
    assert_select "[data-loan-simulator-target=payableBlock][hidden]"
    # [reference, captured 2026-12-01] the never state: the can't-estimate
    # line in place of the date, then the rate note with the figure
    # ($48.76 at 9750 @ 6%: exact interest rounded up to the cent plus
    # one cent).
    assert_select "[data-loan-simulator-target=noPayoff]:not([hidden])",
      text: "Payoff Date We can't estimate a payoff date for this payment amount."
    assert_select "[data-loan-simulator-target=neverNote]:not([hidden])",
      text: "The 6% interest rate on your loan will increase your debt by $48.76 per month. Paying less than this amount means your loan will never be fully paid."
    # [reference, captured 2026-12-01] the payment hint swaps to the
    # interest line on first paint too.
    assert_select "[data-loan-simulator-target=paymentHint]", text: "$40.00 is less than your estimated monthly interest."
  end

  test "a minimum that never pays off hides the simulator comparison on first paint (#254) [engineering]" do
    # #254 item 3: with a never-paying neutral (minimum) plan the savings
    # comparison is meaningless and starts hidden.
    @loan.update!(minimum_payment: 40_000)
    MonthlyTarget.clear!(@cat)
    get @edit_path
    assert_response :success
    assert_select "[data-loan-simulator-target=comparisonBlock][hidden]"
    assert_select "[data-loan-simulator-target=neverNote]:not([hidden])"
  end

  test "a zero rate with a zero minimum renders the edit page (#254) [engineering]" do
    # #254 item 1: the zero-payment guard keeps the page from 500ing.
    @loan.update!(interest_rate: 0, minimum_payment: 0)
    MonthlyTarget.clear!(@cat)
    get @edit_path
    assert_response :success
    # the never state still applies, but at a 0% rate the exact interest is
    # 0 so the "increase your debt by $0.01" note stays hidden [engineering]
    assert_select "[data-loan-simulator-target=neverNote][hidden]"
  end

  test "invalid loan input re-renders with the error and keeps the values" do
    patch_loan(rate: "6%", payment: "300")
    assert_response :unprocessable_entity
    assert_select "input#account_rate[value=?]", "6%"
    assert_select "input#account_payment[value=?]", "300"
    assert_equal BigDecimal("6"), @loan.reload.interest_rate
  end

  test "escrow edits save on mortgages and are ignored on other loans" do
    post "#{@base}/accounts", params: { account: { name: "Home", type: "mortgage", balance: "1000", rate: "5", payment: "100", escrow_choice: "no", pair: "none" } }
    mortgage = @plan.accounts.find_by!(name: "Home")
    patch "#{@base}/accounts/#{mortgage.public_id}", params: { account: { name: "Home", note: "", rate: "5", payment: "100", escrow: "20" } }
    assert_response :redirect
    assert_equal 20_000, mortgage.reload.escrow

    # [engineering] blank clears the amount (single amount input in the
    # reference; the empty-save path was not captured).
    patch "#{@base}/accounts/#{mortgage.public_id}", params: { account: { name: "Home", note: "", rate: "5", payment: "100", escrow: "" } }
    assert_response :redirect
    assert_nil mortgage.reload.escrow

    patch_loan(rate: "6", payment: "300", escrow: "20")
    assert_response :redirect
    assert_nil @loan.reload.escrow
  end

  test "non-loan accounts keep the name-and-note-only form" do
    cash = @plan.accounts.create!(name: "Cash", type: "cash")
    get "#{@base}/accounts/#{cash.public_id}/edit"
    assert_response :success
    assert_select "input#account_rate", 0
    assert_select "input#account_payment", 0
    patch "#{@base}/accounts/#{cash.public_id}", params: { account: { name: "Cash", note: "n", rate: "9", payment: "9" } }
    assert_response :redirect
    assert_nil cash.reload.interest_rate
    assert_nil cash.minimum_payment
  end
end
