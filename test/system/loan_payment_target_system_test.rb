require "application_system_test_case"

# #66 LOAN-06: the Debt Payment Target click path in a real browser, normal
# user interaction only. Synthetic data; dates come from the app's own clock.
class LoanPaymentTargetSystemTest < ApplicationSystemTestCase
  setup do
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
    @loan.update!(paired_category: @cat)
    @cash = Account.open!(budget: @plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 1_000_000 })
  end

  test "creating a debt payment target from the loan page opens the paired category and the grid shows the need" do
    visit edit_users_budget_account_path(@plan.public_id, @loan.public_id)
    page.execute_script("document.querySelector('#loan-payment-target').scrollIntoView({ block: 'center' })")
    save_screenshot("c6_loan_edit_target_section.png")
    # The link is the last control on a page barely taller than the viewport,
    # so it always rests at the viewport's bottom edge, where CDP coordinate
    # clicks are lost (harness lost-click traces: rect 284,1222 in a
    # 1400x1257 viewport). Dispatch the same click in-page instead.
    link = find_link("Create Debt Payment Target")
    page.execute_script("arguments[0].click()", link.native)
    assert_current_path %r{/categories/#{@cat.public_id}/target}
    assert_text "DEBT PAYMENT TARGET"
    save_screenshot("c6_target_editor.png")

    # wait for the field controller before typing: the submit stays disabled
    # until it has wired the input events (same sync as the target system test)
    assert_selector "[data-controller~=field][data-field-ready=true]"
    fill_in "Monthly Payment", with: "400"
    assert_button "Create target", disabled: false
    settled_click_button_until "Create target"
    assert_text "Target saved."
    assert_text "$400.00 every month"
    save_screenshot("c6_target_saved.png")

    # [reference, captured 2026-12-01] the funded-state row wording:
    # "$400.00 needed by the 31st" with nothing assigned, "$200.00 more
    # needed by the 31st" partially funded, "Funded" fully funded.
    due = "by the #{Date.current.end_of_month.day.ordinalize}"
    visit users_budget_path(@plan.public_id)
    assert_text "$400.00 needed #{due}"
    save_screenshot("c6_grid_need.png")

    find("[data-testid='assigned-editor-#{@cat.public_id}']").click
    fill_in "Assigned for Car Cat", with: "200"
    find_field("Assigned for Car Cat").send_keys(:enter)
    assert_text "$200.00 more needed #{due}"
    save_screenshot("c6_grid_partial.png")

    # [reference] the partially funded panel reads "Assign $200.00 more to
    # meet your target."
    visit target_users_budget_category_path(@plan.public_id, @cat.public_id)
    assert_text "Assign $200.00 more to meet your target."
    save_screenshot("c6_panel_partial.png")

    visit users_budget_path(@plan.public_id)
    find("[data-testid='assigned-editor-#{@cat.public_id}']").click
    fill_in "Assigned for Car Cat", with: "400"
    find_field("Assigned for Car Cat").send_keys(:enter)
    assert_text "Funded"
    save_screenshot("c6_grid_funded.png")

    # [reference] the fully funded panel reads "You've met your target!"
    visit target_users_budget_category_path(@plan.public_id, @cat.public_id)
    assert_text "You've met your target!"
    save_screenshot("c6_panel_funded.png")

    visit users_budget_path(@plan.public_id)
    find("[data-testid='assigned-editor-#{@cat.public_id}']").click
    fill_in "Assigned for Car Cat", with: "0"
    find_field("Assigned for Car Cat").send_keys(:enter)
    assert_text "$400.00 needed #{due}"
  end

  # #66 LOAN-08 Slice D: pick a payoff date in the editor and the amount
  # recomputes; save persists the date and the due day and the editor
  # reopens on them [reference, captured 2026-12-01]. Synthetic figures.
  test "picking a payoff date recomputes the amount and the save keeps the date and due day [reference]" do
    @loan.update!(interest_rate: 6, minimum_payment: 300_000)
    first = Date.current.next_month.beginning_of_month
    picked = first.advance(months: 5) # 6 payments out
    expected = LoanPayoff.payment_for_months(principal: 10_000_000, rate_percent: 6, months: 6)

    visit target_users_budget_category_path(@plan.public_id, @cat.public_id)
    assert_text "DEBT PAYMENT TARGET"
    assert_selector "[data-controller~=debt-target]"
    find("[data-debt-target-target=dateButton]").click
    assert_selector ".debt-target__picker:not([hidden])"
    save_screenshot("d_picker_open.png")
    # the picker opens on the projected payoff year (36 months out); step
    # the year nav to the picked month whatever the calendar month is
    open_year = first.advance(months: 36).year
    (open_year - picked.year).times { find("button[aria-label='Previous year']").click }
    find(".debt-target__month", text: picked.strftime("%b")).click
    assert_no_selector ".debt-target__picker:not([hidden])"

    # [reference] the amount recomputes from the picked date and the
    # summary follows
    assert_equal format("%.2f", expected / 1000.0), find("#target_amount").value
    assert_selector "[data-debt-target-target=dateLabel]", text: picked.strftime("%b %Y")
    assert_selector "[data-debt-target-target=summaryTime]", text: LoanPayoff.editor_time_span(5)
    select "15th", from: "target_due_day"
    save_screenshot("d_editor_picked.png")

    assert_button "Create target", disabled: false
    settled_click_button_until "Create target"
    assert_text "Target saved."
    @cat.reload
    assert_equal picked.beginning_of_month, @cat.goal_target_date
    assert_equal 15, @cat.goal_day
    assert_equal expected, @cat.goal_target

    # [reference] the editor reopens on the saved date and day
    visit target_users_budget_category_path(@plan.public_id, @cat.public_id)
    assert_selector "[data-debt-target-target=dateLabel]", text: picked.strftime("%b %Y")
    assert page.has_select?("target_due_day", selected: "15th")
    assert_equal @plan.currency_format.format_milliunits(expected), find("#target_amount").value
    save_screenshot("d_editor_reopened.png")
  end

  # #66 LOAN-08 parity fix: a payment below the monthly interest shows the
  # reference's warning verbatim, degenerates the summary, clears the payoff
  # date and still saves; the register then carries the persistent warning
  # [reference, captured 2026-12-01]. Synthetic figures.
  test "a below-interest target warns, degenerates the summary and still saves [reference]" do
    @loan.update!(interest_rate: 6, minimum_payment: 300_000)
    # back-date the opening row so the register's month-start interest
    # estimate sees the loan's balance ($50.00 at 10,000 @ 6%).
    @loan.transactions.update_all(date: Date.current.prev_month)
    visit target_users_budget_category_path(@plan.public_id, @cat.public_id)
    assert_selector "[data-controller~=field][data-field-ready=true]"
    # leaving the field commits it, and this form auto-saves a clean commit
    # (field:commit -> submit#submit), so the asserted state is the editor
    # re-rendered for the saved below-interest target.
    fill_in "Monthly Payment", with: "40"
    find_field("Monthly Payment").native.send_keys(:tab)
    assert_text "Target saved."
    assert_equal 40_000, @cat.reload.goal_target
    assert_nil @cat.goal_target_date
    assert_selector "[data-debt-target-target=warning]",
      text: "The 6% interest rate on your loan will increase your debt by $50.01 per month. Paying less than this amount means your loan will never be fully paid."
    within("section[aria-label='Summary']") do
      assert_text "-1 months"
    end
    assert_selector "[data-debt-target-target=payoffField][value='']", visible: :all
    save_screenshot("pf_below_interest_editor.png")

    visit users_budget_account_transactions_path(@plan.public_id, @loan.public_id)
    assert_text "We estimate the interest charges for this loan will be greater than your monthly target. Increase your target to at least $50.01, or to the account minimum of $300.00"
    save_screenshot("pf_below_interest_register.png")
  end
  # Regression: editing a paying amount and leaving the field auto-saved a
  # stale payoff month, and the server refused with "The amount and the
  # payoff month don't agree; pick one of them again." The blur committed
  # the field and field:commit -> submit#submit fired before the input's
  # second blur handler recomputed the payoff month; the recompute now runs
  # on field:commit ahead of the submit.
  test "editing a paying amount and tabbing out saves with the recomputed payoff month" do
    @loan.update!(interest_rate: 6, minimum_payment: 300_000)
    first = Date.current.next_month.beginning_of_month
    expected = LoanPayoff.project(principal: 10_000_000, rate_percent: 6, payment: 500_000).payoff_month(first)

    visit target_users_budget_category_path(@plan.public_id, @cat.public_id)
    assert_text "DEBT PAYMENT TARGET"
    assert_selector "[data-controller~=field][data-field-ready=true]"
    fill_in "Monthly Payment", with: "400"
    settled_click_button_until "Create target"
    assert_text "Target saved."
    assert_equal 400_000, @cat.reload.goal_target

    visit target_users_budget_category_path(@plan.public_id, @cat.public_id)
    assert_selector "[data-controller~=field][data-field-ready=true]"
    fill_in "Monthly Payment", with: "500"
    find_field("Monthly Payment").native.send_keys(:tab)
    assert_text "Target saved."
    assert_no_text "don't agree"
    @cat.reload
    assert_equal 500_000, @cat.goal_target
    assert_equal expected, @cat.goal_target_date

    # the editor reopens on the recomputed month
    visit target_users_budget_category_path(@plan.public_id, @cat.public_id)
    assert_selector "[data-debt-target-target=dateLabel]", text: expected.strftime("%b %Y")
    save_screenshot("fix_amount_edit_recomputed.png")
  end
end
