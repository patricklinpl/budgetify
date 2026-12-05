require "test_helper"

# Income v Expense page and export (#312). Shapes marked [reference] come from
# the YNAB capture on issue #64 (observed 2026-12-04); [engineering] and
# [unverified] choices are named in IncomeExpenseExport and the controller.
# Synthetic data only.
class IncomeExpenseTest < ActionDispatch::IntegrationTest
  include ActiveSupport::Testing::TimeHelpers

  setup do
    travel_to Time.zone.local(2026, 12, 4, 10, 15)
    @user = User.create!(email_address: "ive-export@example.com", password: "password123")
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "IvE plan")
    @plan.update!(date_format: "DD/MM/YYYY")
    @cash = Account.open!(budget: @plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 1_000_000 })
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Loan", "type" => "personalLoan", "balance" => -500_000 })
    audit = @plan.category_groups.create!(name: "TEST Audit")
    needs = @plan.category_groups.create!(name: "Needs")
    @loan_cat = audit.categories.create!(budget: @plan, name: "Loan payment")
    @groceries = needs.categories.create!(budget: @plan, name: "Groceries")
    @inflow = @plan.categories.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
    @writer = TransactionWriter.new(@plan)
    put(50_000, "2026-11-05", category: @inflow, payee: "Employer")
    put(-300_000, "2026-11-10", category: @loan_cat, transfer: @loan)
    put(-10_000, "2026-11-11", category: @groceries, payee: "Shop")
    put(-10_000, "2026-11-12", category: @groceries, payee: "Shop")
    put(-13_210, "2026-11-13", category: @groceries, payee: "Shop")
    put(-7_000, "2026-12-04", memo: "TEST uncategorized probe")
  end

  teardown { travel_back }

  def put(amount, date, category: nil, payee: nil, memo: nil, transfer: nil)
    attrs = { "account_id" => @cash.public_id, "date" => date, "amount" => amount }
    attrs["category_id"] = category.public_id if category
    attrs["payee_name"] = payee if payee
    attrs["memo"] = memo if memo
    attrs["transfer_account_id"] = transfer.public_id if transfer
    @writer.persist_new!(@writer.build(attrs))
  end

  test "[reference] page: months oldest first uppercase, AVERAGE and TOTAL, sections, Total <group> rows, signed Net Income" do
    get users_budget_reflect_income_expense_path(@plan.public_id)
    assert_response :success
    assert_select "h2", "Income v Expense"
    assert_select "th", "OCT 2026"
    assert_select "th", "AVERAGE"
    assert_select "th", "TOTAL"
    header = css_select("thead th").map(&:text)
    assert_equal [ "", "OCT 2026", "NOV 2026", "DEC 2026", "AVERAGE", "TOTAL" ], header.uniq
    assert_select "td", "All Income Sources"
    assert_select "td", "Employer"
    assert_select "td", "Total All Income Sources"
    assert_select "td", "Total Income"
    assert_select "td", "Total TEST Audit"
    assert_select "td", "Total Needs"
    assert_select "#ive-total-income td", text: "$50.00", minimum: 1
    assert_select "#ive-total-expenses td", text: "−$340.21"
    assert_select "#ive-net-income td", text: "−$290.21"
    assert_select "details.reflect-ive__section--income"
    assert_select "details.reflect-ive__section--expense"
    assert_select "details.reflect-ive__group summary", text: "TEST Audit"
    assert_select "a", text: "Income v Expense"
    assert_select "a[href^=?]", users_budget_reflect_income_expense_export_path(@plan.public_id), text: "Export"
  end

  test "[reference] CSV: header, income rows, groups then categories, no Total <group> rows, Total Expenses, Net Income, CRLF, no trailing newline" do
    get users_budget_reflect_income_expense_export_path(@plan.public_id)
    assert_response :success
    assert_select "h1", "Export Report"
    post users_budget_reflect_income_expense_export_path(@plan.public_id)
    assert_response :success
    assert_equal "text/csv", response.media_type
    assert_match(/budgetify-reflect-income-expense-2026-12-04\.csv/, response.headers["Content-Disposition"])
    csv = response.body
    assert_not csv.start_with?("﻿")
    assert_not csv.end_with?("\n")
    assert_equal <<~CSV.chomp.gsub("\n", "\r\n"), csv
      "Category","Oct 2026","Nov 2026","Dec 2026","Average","Total"
      "All Income Sources",0.00,50.00,0.00,16.67,50.00
      "Employer",0.00,50.00,0.00,16.67,50.00
      "Total Income",0.00,50.00,0.00,16.67,50.00
      "TEST Audit",0.00,-300.00,0.00,-100.00,-300.00
      "Loan payment",0.00,-300.00,0.00,-100.00,-300.00
      "Uncategorized",0.00,0.00,-7.00,-2.33,-7.00
      "Uncategorized",0.00,0.00,-7.00,-2.33,-7.00
      "Needs",0.00,-33.21,0.00,-11.07,-33.21
      "Groceries",0.00,-33.21,0.00,-11.07,-33.21
      "Total Expenses",0.00,-333.21,-7.00,-113.40,-340.21
      "Net Income",0.00,-283.21,-7.00,-96.74,-290.21
    CSV
  end
end
