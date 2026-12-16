require "test_helper"

# LOAN-06 (#66): a Debt Payment Target is created from the loan's Edit page,
# opens the paired category, and saving a monthly amount shows
# needed/assigned/underfunded on the grid while the earlier payment stays
# recorded. [reference] audit 2026-11-23: "Create Debt Payment Target opens
# paired category. Save 400 monthly => 400 needed / 0 assigned /
# 400 underfunded, prior payment 300 retained." Synthetic fixtures only.
class LoanPaymentTargetTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = @user.budgets.create!(name: "Household")
    @base = "/users/budgets/#{@plan.public_id}"
    group = @plan.category_groups.create!(name: "Wants")
    @cat = group.categories.create!(budget: @plan, name: "Car Cat")
    post "#{@base}/accounts", params: { account: { name: "Car", type: "autoLoan", balance: "10000", rate: "6", payment: "300", pair: "existing", pair_category: @cat.public_id } }
    @loan = @plan.accounts.find_by!(name: "Car")
    @cash = @plan.accounts.create!(name: "Cash", type: "cash")
    post "#{@base}/accounts/#{@loan.public_id}/loan_payment",
      params: { payment: { from_account_id: @cash.public_id, amount: "300", date: Date.current.iso8601, memo: "November payment", request_id: SecureRandom.uuid } }
    @target_path = "#{@base}/categories/#{@cat.public_id}/target"
  end

  teardown { Rails.cache.clear }

  test "the loan edit page opens the paired category's target page [reference]" do
    get "#{@base}/accounts/#{@loan.public_id}/edit"
    assert_select "#loan-payment-target" do
      assert_select "a[href=?]", @target_path, text: "Create Debt Payment Target"
    end

    get @target_path
    assert_select "p.shell-eyebrow", text: "Debt payment target"
    assert_select "label[for=target_amount]", text: "Monthly Payment"

    # a non-loan category keeps the monthly target editor
    other = @plan.category_groups.first.categories.create!(budget: @plan, name: "Groceries")
    get "#{@base}/categories/#{other.public_id}/target"
    assert_select "p.shell-eyebrow", text: "Monthly target"
    assert_select "label[for=target_amount]", text: "Set aside every month"
  end

  test "a loan without a paired category cannot hold a debt payment target" do
    post "#{@base}/accounts", params: { account: { name: "Pairfree", type: "autoLoan", balance: "5000", rate: "5", payment: "100" } }
    pairfree = @plan.accounts.find_by!(name: "Pairfree")
    get "#{@base}/accounts/#{pairfree.public_id}/edit"
    assert_select "#loan-payment-target" do
      assert_select "a", count: 0
      assert_select "p", text: /no paired category/
    end
  end

  # [engineering] #403: a refused save re-renders with the submitted choices.
  test "a refused debt payment target keeps the submitted due day and payoff month" do
    month = Date.current.beginning_of_month.next_year(4).strftime("%Y-%m")
    patch @target_path, params: { target: { amount: "0", due_day: "15", payoff_month: month } }

    assert_response :unprocessable_entity
    assert_select "#target_amount-err", "Targets require a positive amount."
    assert_select "select[name=?] option[selected]", "target[due_day]", count: 1
    assert_select "select[name=?] option[value='15'][selected]", "target[due_day]"
    assert_select "input[name=?][value=?]", "target[payoff_month]", month
    assert_select "[data-debt-target-target=dateLabel]", Date.strptime(month, "%Y-%m").strftime("%b %Y")
    assert_select "form[data-debt-target-payoff-month-value=?]", month
    assert_not MonthlyTarget.any?(@cat.reload)
  end

  test "a refused debt payment target keeps Last Day of Month and a cleared payoff month" do
    patch @target_path, params: { target: { amount: "400", due_day: "15" } }
    patch @target_path, params: { target: { amount: "0", due_day: "", payoff_month: "" } }

    assert_response :unprocessable_entity
    assert_select "select[name=?] option[value=''][selected]", "target[due_day]"
    assert_select "input[name=?]", "target[payoff_month]" do |fields|
      assert_predicate fields.first["value"].to_s, :empty?
    end
  end

  test "saving 400 monthly shows 400 needed / 0 assigned / 400 underfunded and keeps the payment [reference]" do
    patch @target_path, params: { target: { amount: "400" } }
    assert_redirected_to @target_path
    follow_redirect!
    assert_select "p[role=status]", text: "Target saved."

    @cat.reload
    assert_equal "DEBT", @cat.goal_type
    assert_equal 1, @cat.goal_cadence
    assert_equal 400_000, @cat.goal_target
    assert_nil @cat.goal_target_date

    # [reference, captured 2026-12-01] nothing assigned: the grid row reads
    # "$400.00 needed by the 31st" (the viewed month's last day with no due
    # day set).
    get @base
    row = css_select("tr.data-table__row").find { |r| r.at_css(".budget-grid__label")&.text&.strip == "Car Cat" }
    assert_equal "$400.00 needed by the #{Date.current.end_of_month.day.ordinalize}", row.at_css(".budget-grid__need-text").text.strip
    assert_nil row.at_css(".budget-grid__more")

    # [reference] 400 underfunded: the 300 overspend and the 400 target need
    # resolve to the 400 target need (max of the two), not their sum.
    assert_equal 400_000, AutoAssign.underfunded_total(@plan)

    # [reference] the prior 300 payment is retained: balances, category
    # activity and both register rows unchanged by the target.
    assert_equal(-9_750_000, @loan.reload.balance)
    assert_equal(-300_000, @cash.reload.balance)
    assert_equal(-300_000, @cat.reload.month_categories.sum(:activity))
    source = @cash.transactions.not_deleted.find_by!(category_id: @cat.id)
    assert_equal "Payment: Car", source.payee.name
    assert_equal(-300_000, source.amount)
    assert_equal 300_000, source.transfer_transaction.amount

    # the target editor now shows the saved debt target and offers to adjust it
    get @target_path
    assert_select "p", text: /Target: \$400\.00 every month\./
    get "#{@base}/accounts/#{@loan.public_id}/edit"
    assert_select "a[href=?]", @target_path, text: "Review Debt Payment Target"
  end

  test "funded states on the grid row and the target page follow YNAB [reference]" do
    patch @target_path, params: { target: { amount: "400" } }
    follow_redirect!
    due = "by the #{Date.current.end_of_month.day.ordinalize}"
    grid_row = lambda do
      get @base
      css_select("tr.data-table__row").find { |r| r.at_css(".budget-grid__label")&.text&.strip == "Car Cat" }
    end

    # [reference, captured 2026-12-01] partially funded: the row reads the
    # remaining amount ("$200.00 more needed by the 31st") and the panel
    # reads "Assign $200.00 more to meet your target."
    patch "#{@base}/categories/#{@cat.public_id}/assign", params: { assigned: { amount: "200" } }
    assert_equal "$200.00 more needed #{due}", grid_row.call.at_css(".budget-grid__need-text").text.strip
    get @target_path
    assert_select "p", text: /Assign \$200\.00 more to meet your target\./

    # [reference, captured 2026-12-01] fully funded: the row reads "Funded"
    # with no amount or by-phrase, and the panel reads "You've met your
    # target!".
    patch "#{@base}/categories/#{@cat.public_id}/assign", params: { assigned: { amount: "400" } }
    assert_equal "Funded", grid_row.call.at_css(".budget-grid__need-text").text.strip
    get @target_path
    assert_select "p", text: /You've met your target!/
    assert_select "p", text: /more to meet your target/, count: 0

    # [reference, captured 2026-12-01] unassigning restores the unfunded row.
    patch "#{@base}/categories/#{@cat.public_id}/assign", params: { assigned: { amount: "0" } }
    assert_equal "$400.00 needed #{due}", grid_row.call.at_css(".budget-grid__need-text").text.strip
  end

  test "a due day changes the row's by-phrase [reference]" do
    patch @target_path, params: { target: { amount: "400", due_day: "15" } }
    follow_redirect!
    @cat.reload
    flunk "due day not saved by this editor (goal_day=#{@cat.goal_day.inspect})" unless @cat.goal_day == 15

    get @base
    row = css_select("tr.data-table__row").find { |r| r.at_css(".budget-grid__label")&.text&.strip == "Car Cat" }
    assert_equal "$400.00 needed by the 15th", row.at_css(".budget-grid__need-text").text.strip
  end

  test "a debt target can be removed and rejects a zero amount" do
    patch @target_path, params: { target: { amount: "0" } }
    assert_response :unprocessable_entity
    assert_select "#target_amount-err", text: /Targets require a positive amount/
    assert_nil @cat.reload.goal_type

    patch @target_path, params: { target: { amount: "400" } }
    delete @target_path
    assert_redirected_to @target_path
    assert_nil @cat.reload.goal_type
    assert_nil @cat.goal_target

    # [reference] removing the target leaves the payment recorded.
    assert_equal(-9_750_000, @loan.reload.balance)
    assert_equal(-300_000, @cat.month_categories.sum(:activity))
  end

  test "the model refuses a debt target on a category with no open paired loan [engineering]" do
    plain = @plan.category_groups.first.categories.create!(budget: @plan, name: "Plain")
    error = assert_raises(MonthlyTarget::Refused) { MonthlyTarget.set_debt!(plain, 400_000, month: Date.current.beginning_of_month) }
    assert_equal "A debt payment target belongs on a category paired with an open loan account.", error.message

    # closing the loan un-pairs the category for targeting purposes
    @loan.update!(closed: true)
    assert_not @cat.reload.loan_paired?
    assert_raises(MonthlyTarget::Refused) { MonthlyTarget.set_debt!(@cat, 400_000, month: Date.current.beginning_of_month) }
  end

  test "a debt target does not replace a different kind of target [engineering]" do
    @cat.update!(goal_type: "NEED", goal_cadence: 1, goal_target: 50_000)
    error = assert_raises(MonthlyTarget::Refused) { MonthlyTarget.set_debt!(@cat, 400_000, month: Date.current.beginning_of_month) }
    assert_equal "This category has a different kind of target. Remove it first; replacing it is not built.", error.message
    assert_equal "NEED", @cat.reload.goal_type
  end

  # #66 LOAN-08 Slice D: the payoff month and due day save with the amount
  # [reference, captured 2026-12-01: "Jun 2029" survived the save and the
  # editor reopened showing it; "Every 15th" saved as "by the 15th"]. The
  # amount is the editor's own recompute for the picked date; the server
  # stores what the editor showed.
  test "saving the payoff month and due day persists them and the editor reopens on them [reference]" do
    first = Date.current.next_month.beginning_of_month
    principal = -@loan.reload.balance # the setup payment already took 300
    payoff = first.advance(months: 24) # 25 payments, a whole 2 years out
    payment = LoanPayoff.payment_for_months(principal: principal, rate_percent: 6, months: 25)
    dollars = format("%.2f", payment / 1000.0)

    patch @target_path, params: { target: { amount: dollars, payoff_month: payoff.strftime("%Y-%m"), due_day: "15" } }
    assert_redirected_to @target_path

    @cat.reload
    assert_equal "DEBT", @cat.goal_type
    assert_equal payment, @cat.goal_target
    assert_equal payoff.beginning_of_month, @cat.goal_target_date
    assert_equal 15, @cat.goal_day

    get @target_path
    money = ->(milliunits) { ActiveSupport::NumberHelper.number_to_currency(milliunits / 1000.0) }
    projected = LoanPayoff.project(principal: principal, rate_percent: 6, payment: payment)

    # the payoff button and the hidden field show the saved date, and the
    # Every select shows the saved day
    assert_select "button[data-debt-target-target=dateButton]", text: /#{payoff.strftime("%b %Y")}/
    assert_select "input[name=?][value=?]", "target[payoff_month]", payoff.strftime("%Y-%m")
    assert_select "select[name=?] option[value='15'][selected]", "target[due_day]"
    # the amount field is prefilled with the saved payment
    assert_select "input[name=?][value=?]", "target[amount]", money.call(payment)

    # the summary block: [reference] a whole-year span phrases as "2 years"
    assert_select "dd[data-debt-target-target=summaryMinimum]", text: "$300.00"
    assert_select "dd[data-debt-target-target=summaryTime]", text: LoanPayoff.editor_time_span(24)
    assert_equal "2 years", LoanPayoff.editor_time_span(24) # pinned: the payoff is 25 payments out
    assert_select "dd[data-debt-target-target=summaryRemaining]", text: money.call(projected.total_payment)
    assert_select "dd[data-debt-target-target=summaryPrincipal]", text: "$9,750.00"
    assert_select "dt", text: "Interest (6%)"
    assert_select "dd[data-debt-target-target=summaryInterest]", text: money.call(projected.interest_accrued)

    # above the minimum, the comparison line mirrors the simulator's wording
    assert_select "[data-debt-target-target=comparisonHeading]",
      text: "Paying +#{money.call(payment - 300_000)} extra every month"
    assert_select "[data-debt-target-target=interestLabel]", text: "Interest Savings"
    assert_select "[data-debt-target-target=timeLabel]", text: "Time Savings"
  end

  test "the editor before any target shows the minimum and its projected payoff [engineering]" do
    first = Date.current.next_month.beginning_of_month
    projected = LoanPayoff.project(principal: -@loan.reload.balance, rate_percent: 6, payment: 300_000)
    payoff = projected.payoff_month(first)

    get @target_path
    assert_select "label[for=target_amount]", text: "Monthly Payment"
    assert_select "input[name=?][value=?]", "target[amount]", "$300.00"
    assert_select "button[data-debt-target-target=dateButton]", text: /#{payoff.strftime("%b %Y")}/
    assert_select "select[name=?] option[value=''][selected]", "target[due_day]"
    assert_select "[data-debt-target-target=comparisonHeading]", text: "Paying the minimum every month"
    assert_select "[data-debt-target-target=interestLabel]", text: "Interest Remaining"
  end

  test "a past payoff month and an out-of-range due day are refused [engineering]" do
    patch @target_path, params: { target: { amount: "400", payoff_month: "2020-01", due_day: "15" } }
    assert_response :unprocessable_entity
    assert_select "#target_amount-err", text: /Choose a payoff month from this month on/
    assert_nil @cat.reload.goal_type

    patch @target_path, params: { target: { amount: "400", payoff_month: Date.current.next_month.strftime("%Y-%m"), due_day: "32" } }
    assert_response :unprocessable_entity
    assert_select "#target_amount-err", text: /Choose a day of the month from 1 to 31/
    assert_nil @cat.reload.goal_type
  end

  test "a malformed payoff month is a loud refusal, not a silent drop [engineering]" do
    patch @target_path, params: { target: { amount: "400", payoff_month: "2026-13", due_day: "15" } }
    assert_response :unprocessable_entity
    assert_select "#target_amount-err", text: /Enter a valid payoff month/
    assert_nil @cat.reload.goal_type
  end

  test "an amount and payoff month that disagree are refused [engineering]" do
    # the editor submits a pair that agrees by construction; a crafted POST
    # storing $100/mo with a payoff a year out would be silent drift
    crafted = Date.current.next_month.beginning_of_month.advance(months: 12).strftime("%Y-%m")
    patch @target_path, params: { target: { amount: "100", payoff_month: crafted } }
    assert_response :unprocessable_entity
    assert_select "#target_amount-err", text: /don't agree/
    assert_nil @cat.reload.goal_type
  end

  test "a typed amount saves with the payoff month its own projection lands on [engineering]" do
    first = Date.current.next_month.beginning_of_month
    projected = LoanPayoff.project(principal: -@loan.reload.balance, rate_percent: 6, payment: 350_000)
    payoff = projected.payoff_month(first)

    patch @target_path, params: { target: { amount: "350", payoff_month: payoff.strftime("%Y-%m") } }
    assert_redirected_to @target_path
    @cat.reload
    assert_equal 350_000, @cat.goal_target
    assert_equal payoff.beginning_of_month, @cat.goal_target_date
  end

  test "a below-interest target warns but saves with no payoff month [reference]" do
    # [reference, captured 2026-12-01] the reference editor warns verbatim
    # and ACCEPTS the save; no payoff date is stored, the summary
    # degenerates to Time Remaining "-1 months" with zeroed figures, and
    # the comparison lines vanish. The warning's figure here is $48.76:
    # the exact interest (9750 @ 6% after this month's $300 payment and its
    # held-back $50 interest, $48.75) rounded up to the cent plus one cent
    # ($48.76, the same figure the capture showed), and the trigger is
    # equality-inclusive at the exact interest; the capture's $48.76 at
    # 9750 @ 6% follows the same rule, settling the earlier one-cent
    # deviation note. This reverses
    # Slice D's deliberate refusal (#266) on capture evidence.
    patch @target_path, params: { target: { amount: "40" } }
    assert_redirected_to @target_path
    @cat.reload
    assert_equal 40_000, @cat.goal_target
    assert_nil @cat.goal_target_date

    get @target_path
    assert_select "[data-debt-target-target=warning]:not([hidden])",
      text: "The 6% interest rate on your loan will increase your debt by $48.76 per month. Paying less than this amount means your loan will never be fully paid."
    assert_select "[data-debt-target-target=summaryTime]", text: "-1 months"
    assert_select "[data-debt-target-target=summaryRemaining]", text: "$0.00"
    assert_select "[data-debt-target-target=summaryPrincipal]", text: "$0.00"
    assert_select "[data-debt-target-target=summaryInterest]", text: "$0.00"
    assert_select "[data-debt-target-target=comparisonBlock][hidden]"
    assert_select "[data-debt-target-target=payoffField][value='']"
    assert_select "[data-debt-target-target=dateLabel]", text: ""
  end

  test "a crafted below-interest pair saves with the payoff month dropped [reference]" do
    # [reference, captured 2026-12-01] YNAB accepts a below-interest target
    # and stores no payoff date; the pair is not refused.
    crafted = Date.current.next_month.beginning_of_month.advance(months: 12).strftime("%Y-%m")
    patch @target_path, params: { target: { amount: "40", payoff_month: crafted } }
    assert_redirected_to @target_path
    @cat.reload
    assert_equal 40_000, @cat.goal_target
    assert_nil @cat.goal_target_date
  end

  test "the register warns while the paired target is below the estimated interest [reference]" do
    # [reference, captured 2026-12-01] the account page carries the warning
    # verbatim. The figure is the exact month-start interest (10,000 @ 6%,
    # $50.00) rounded up to the cent plus one cent, $50.01 - this settles
    # the earlier $48.75/$48.76 deviation note - and the trigger is
    # equality-inclusive at the exact unrounded interest.
    # Back-date the opening row so the loan predates the month, like the
    # reference loan.
    @loan.transactions.where(opening_balance: true).update_all(date: Date.current.prev_month)
    patch @target_path, params: { target: { amount: "40" } }
    get "#{@base}/accounts/#{@loan.public_id}/transactions"
    assert_response :success
    assert_select "p.plan-settings__warning",
      text: "We estimate the interest charges for this loan will be greater than your monthly target. Increase your target to at least $50.01, or to the account minimum of $300.00"

    # [reference, captured 2026-12-01] equality warns: a target of exactly
    # the exact interest still never pays off.
    patch @target_path, params: { target: { amount: "50" } }
    get "#{@base}/accounts/#{@loan.public_id}/transactions"
    assert_select "p.plan-settings__warning",
      text: "We estimate the interest charges for this loan will be greater than your monthly target. Increase your target to at least $50.01, or to the account minimum of $300.00"

    patch @target_path, params: { target: { amount: "400" } }
    get "#{@base}/accounts/#{@loan.public_id}/transactions"
    assert_select "p.plan-settings__warning", count: 0
  end

  test "the debt editor links to the payoff simulator (spec item 5) [engineering]" do
    get @target_path
    assert_select "a[href=?]", "#{@base}/accounts/#{@loan.public_id}/edit#loan-simulator", text: "Open Calculator"
  end
end
