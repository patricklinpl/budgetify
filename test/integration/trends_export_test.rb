require "test_helper"
require "zlib"

# Spending Trends export (#312). Shapes marked [reference] come from the YNAB
# captures on issue #64 (observed 2026-12-04, including the Uncategorized
# follow-up); [engineering] and [unverified] choices are named in TrendsExport.
# Synthetic data only.
class TrendsExportTest < ActionDispatch::IntegrationTest
  include ActiveSupport::Testing::TimeHelpers

  setup do
    travel_to Time.zone.local(2026, 12, 4, 10, 15)
    @user = User.create!(email_address: "trends-export@example.com", password: "password123")
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Trends export plan")
    @plan.update!(date_format: "DD/MM/YYYY")
    @cash = Account.open!(budget: @plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 1_000_000 })
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Loan", "type" => "personalLoan", "balance" => -500_000 })
    audit = @plan.category_groups.create!(name: "TEST Audit")
    needs = @plan.category_groups.create!(name: "Needs")
    @loan_cat = audit.categories.create!(budget: @plan, name: "Loan payment")
    @groceries = needs.categories.create!(budget: @plan, name: "Groceries")
    @writer = TransactionWriter.new(@plan)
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

  # Reads a stored-method ZIP back with the standard library only.
  def unzip(bytes)
    files = {}
    pos = 0
    while bytes.byteslice(pos, 4) == "PK\x03\x04".b
      _sig, _v, _flag, method, _t, _d, crc, csize, usize, nlen, xlen = bytes.byteslice(pos, 30).unpack("VvvvvvVVVvv")
      name = bytes.byteslice(pos + 30, nlen).force_encoding("UTF-8")
      data = bytes.byteslice(pos + 30 + nlen + xlen, csize)
      assert_equal 0, method
      assert_equal crc, Zlib.crc32(data)
      files[name] = data.force_encoding("UTF-8")
      pos += 30 + nlen + xlen + csize
    end
    files
  end

  def download
    post users_budget_reflect_trends_export_path(@plan.public_id)
    assert_response :success
    unzip(response.body.b)
  end

  test "[reference] one ZIP named budgetify-reflect-spending-trends-YYYY-MM-DD.zip with the grid and transactions CSVs" do
    files = download
    assert_equal "application/zip", response.media_type
    assert_match(/budgetify-reflect-spending-trends-2026-12-04\.zip/, response.headers["Content-Disposition"])
    assert_equal [ "budgetify-reflect-spending-trends-2026-12-04-transactions.csv", "budgetify-reflect-spending-trends-2026-12-04.csv" ], files.keys.sort
  end

  test "[reference] grid: quoted text, plain negative numbers, months oldest first, plan order, Uncategorized between the groups, CRLF, no trailing newline, no BOM" do
    grid = download["budgetify-reflect-spending-trends-2026-12-04.csv"]
    assert_not grid.start_with?("﻿")
    assert_not grid.end_with?("\n")
    assert_equal <<~CSV.chomp.gsub("\n", "\r\n"), grid
      "Category Group","Category","Oct 2026","Nov 2026","Dec 2026","Average","Total"
      "TEST Audit","Loan payment",0.00,-300.00,0.00,-100.00,-300.00
      "","Uncategorized",0.00,0.00,-7.00,-2.33,-7.00
      "Needs","Groceries",0.00,-33.21,0.00,-11.07,-33.21
    CSV
  end

  test "[reference] transactions: register columns, newest first, uncategorized row first with empty payee and categories" do
    transactions = download["budgetify-reflect-spending-trends-2026-12-04-transactions.csv"]
    assert_not transactions.end_with?("\n")
    lines = transactions.split("\r\n")
    assert_equal '"Account","Flag","Date","Payee","Category Group/Category","Category Group","Category","Memo","Outflow","Inflow","Cleared"', lines.first
    assert_equal %("Cash","","04/12/2026","","","","","TEST uncategorized probe",$7.00,$0.00,"Uncleared"), lines[1]
    assert_equal %("Cash","","13/11/2026","Shop","Needs: Groceries","Needs","Groceries","",$13.21,$0.00,"Uncleared"), lines[2]
    assert_equal %("Cash","","12/11/2026","Shop","Needs: Groceries","Needs","Groceries","",$10.00,$0.00,"Uncleared"), lines[3]
    assert_equal %("Cash","","11/11/2026","Shop","Needs: Groceries","Needs","Groceries","",$10.00,$0.00,"Uncleared"), lines[4]
    assert_equal %("Cash","","10/11/2026","Transfer : Loan","TEST Audit: Loan payment","TEST Audit","Loan payment","",$300.00,$0.00,"Uncleared"), lines[5]
    assert_equal 6, lines.size
  end

  test "[reference] split lines have an empty payee and memo" do
    wants = @plan.category_groups.create!(name: "Wants").categories.create!(budget: @plan, name: "Fun")
    attrs = { "account_id" => @cash.public_id, "date" => "2026-11-14", "amount" => -30_000, "payee_name" => "Mart",
              "subtransactions" => [ { "amount" => -10_000, "category_id" => @groceries.public_id }, { "amount" => -20_000, "category_id" => wants.public_id } ] }
    @writer.persist_new!(@writer.build(attrs))
    lines = download["budgetify-reflect-spending-trends-2026-12-04-transactions.csv"].split("\r\n")
    assert_includes lines, %("Cash","","14/11/2026","","Needs: Groceries","Needs","Groceries","",$10.00,$0.00,"Uncleared")
    assert_includes lines, %("Cash","","14/11/2026","","Wants: Fun","Wants","Fun","",$20.00,$0.00,"Uncleared")
    assert_not lines.any? { |line| line.include?("Mart") }, "the split parent's payee does not appear on its lines"
  end

  test "[engineering] the export follows the category and account filters, including the Uncategorized box" do
    savings = Account.open!(budget: @plan, attributes: { "name" => "Savings", "type" => "checking", "balance" => 0 })
    @writer.persist_new!(@writer.build("account_id" => savings.public_id, "date" => "2026-11-15", "amount" => -5_000, "category_id" => @groceries.public_id, "payee_name" => "Shop"))
    filters = { filtered: "1", categories: [ @groceries.public_id ], accounts: [ @cash.public_id ], start: "2026-10", end: "2026-12" }
    get users_budget_reflect_trends_export_path(@plan.public_id), params: filters
    assert_response :success
    assert_select "input[type=hidden][name='categories[]'][value=?]", @groceries.public_id
    assert_select "input[type=hidden][name='accounts[]'][value=?]", @cash.public_id
    assert_select "input[type=hidden][name=filtered][value=1]"

    post users_budget_reflect_trends_export_path(@plan.public_id), params: filters
    assert_response :success
    files = unzip(response.body.b)
    grid = files["budgetify-reflect-spending-trends-2026-12-04.csv"]
    assert_equal <<~CSV.chomp.gsub("\n", "\r\n"), grid
      "Category Group","Category","Oct 2026","Nov 2026","Dec 2026","Average","Total"
      "Needs","Groceries",0.00,-33.21,0.00,-11.07,-33.21
    CSV
    lines = files["budgetify-reflect-spending-trends-2026-12-04-transactions.csv"].split("\r\n")
    assert_equal 4, lines.size # header plus the three cash groceries rows
    assert_not lines.any? { |line| line.include?("Savings") }, "the account filter excludes the savings account's row"
    assert_not lines.any? { |line| line.include?("TEST Audit") }, "the category filter excludes the loan payment"

    # The Uncategorized box carried as uncategorized=1 keeps the probe row.
    post users_budget_reflect_trends_export_path(@plan.public_id), params: filters.merge(uncategorized: "1")
    assert_response :success
    grid = unzip(response.body.b)["budgetify-reflect-spending-trends-2026-12-04.csv"]
    assert_includes grid.split("\r\n"), '"","Uncategorized",0.00,0.00,-7.00,-2.33,-7.00'
  end

  test "the report page links to the Export Report dialog and the dialog posts the download" do
    get users_budget_reflect_trends_path(@plan.public_id)
    assert_response :success
    assert_select "a[href=?]", users_budget_reflect_trends_export_path(@plan.public_id, start: "2026-10", end: "2026-12"), text: "Export"
    get users_budget_reflect_trends_export_path(@plan.public_id, start: "2026-10", end: "2026-12")
    assert_response :success
    assert_select "h1", "Export Report"
    assert_select "form[action=?][method=post]", users_budget_reflect_trends_export_path(@plan.public_id)
  end

  test "explicitly selecting no accounts exports two header-only files" do
    post users_budget_reflect_trends_export_path(@plan.public_id), params: { accounts_filtered: "1" }
    assert_response :success
    files = unzip(response.body.b)
    assert_equal 2, files.size
    files.each_value { |csv| assert_equal 1, csv.lines.size }
  end
end
