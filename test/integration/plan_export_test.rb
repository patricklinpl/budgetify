require "test_helper"
require "zlib"

# Export Plan (#62 EXPORT-01). Shapes marked [reference] come from the YNAB
# capture on issue #62 (observed 2026-12-04); [engineering] and [unverified]
# choices are named in PlanExport. Synthetic data only.
class PlanExportTest < ActionDispatch::IntegrationTest
  include ActiveSupport::Testing::TimeHelpers

  setup do
    travel_to Time.zone.local(2026, 12, 4, 10, 15)
    @user = User.create!(email_address: "export@example.com", password: "password123")
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Export plan")
    @plan.update!(date_format: "DD/MM/YYYY")
    @checking = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    group = @plan.category_groups.create!(name: "Needs")
    @groceries = group.categories.create!(budget: @plan, name: "Groceries")
    @writer = TransactionWriter.new(@plan)
    put(-10_000, "2026-12-02", payee: "Corner, Shop", memo: 'He said "hi"')
    put(-2_500, "2026-12-04", payee: "=SUM(A1)", memo: "")
  end

  teardown { travel_back }

  def put(amount, date, payee:, memo:)
    attrs = { "account_id" => @checking.public_id, "date" => date, "amount" => amount, "category_id" => @groceries.public_id, "payee_name" => payee, "memo" => memo }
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
      assert_equal usize, csize
      assert_equal crc, Zlib.crc32(data)
      files[name] = data.force_encoding("UTF-8")
      pos += 30 + nlen + xlen + csize
    end
    files
  end

  def download
    post users_budget_export_path(@plan.public_id)
    assert_response :success
    unzip(response.body.b)
  end

  test "[reference] one ZIP with Plan.csv and Register.csv named for the plan and the local time" do
    files = download
    assert_equal "application/zip", response.media_type
    assert_match(/Budgetify Export - Export plan as of 2026-12-04 10-15\.zip/, response.headers["Content-Disposition"])
    assert_equal [ "Export plan as of 2026-12-04 10-15 - Plan.csv", "Export plan as of 2026-12-04 10-15 - Register.csv" ], files.keys.sort
  end

  test "[reference] Register.csv: quoted text, unquoted $ money, CRLF, no trailing newline, newest first, no BOM" do
    register = download.values.find { |text| text.start_with?('"Account"') }
    assert_not register.start_with?("\uFEFF")
    assert_not register.end_with?("\n")
    lines = register.split("\r\n")
    assert_equal '"Account","Flag","Date","Payee","Category Group/Category","Category Group","Category","Memo","Outflow","Inflow","Cleared"', lines.first
    assert_equal %("Checking","","04/12/2026","'=SUM(A1)","Needs: Groceries","Needs","Groceries","",$2.50,$0.00,"Uncleared"), lines[1]
    assert_equal %("Checking","","02/12/2026","Corner, Shop","Needs: Groceries","Needs","Groceries","He said ""hi""",$10.00,$0.00,"Uncleared"), lines[3] # lines[2] is the same-day Starting Balance row
  end

  test "[reference] the starting balance is an Inflow: Ready to Assign inflow, $0.00 outflow" do
    register = download.values.find { |text| text.start_with?('"Account"') }
    row = register.split("\r\n").find { |l| l.include?("Starting Balance") }
    assert_match(/"Inflow: Ready to Assign".*\$0\.00,\$100\.00,"Cleared"\z/, row)
  end

  test "[reference] a split is one row per line with its own category and amount, memo Split (1/2) " do
    other = @plan.category_groups.create!(name: "Wants").categories.create!(budget: @plan, name: "Fun")
    attrs = { "account_id" => @checking.public_id, "date" => "2026-12-03", "amount" => -30_000, "payee_name" => "Mart",
              "subtransactions" => [ { "amount" => -10_000, "category_id" => @groceries.public_id }, { "amount" => -20_000, "category_id" => other.public_id } ] }
    @writer.persist_new!(@writer.build(attrs))
    lines = download.values.find { |text| text.start_with?('"Account"') }.split("\r\n")
    assert_includes lines, %("Checking","","03/12/2026","Mart","Needs: Groceries","Needs","Groceries","Split (1/2) ",$10.00,$0.00,"Uncleared")
    assert_includes lines, %("Checking","","03/12/2026","Mart","Wants: Fun","Wants","Fun","Split (2/2) ",$20.00,$0.00,"Uncleared")
  end

  test "[reference] Plan.csv: month by month ascending, Mon YYYY, plan category order, no totals" do
    @writer.persist_new!(@writer.build("account_id" => @checking.public_id, "date" => "2026-11-10", "amount" => -4_000, "category_id" => @groceries.public_id))
    plan = download.values.find { |text| text.start_with?('"Month"') }
    lines = plan.split("\r\n")
    assert_equal '"Month","Category Group/Category","Category Group","Category","Assigned","Activity","Available"', lines.first
    assert_includes lines, '"Nov 2026","Needs: Groceries","Needs","Groceries",$0.00,-$4.00,-$4.00'
    assert_includes lines, '"Dec 2026","Needs: Groceries","Needs","Groceries",$0.00,-$12.50,-$12.50'
    months = lines.drop(1).map { |l| l[/\A"(\w{3} \d{4})"/, 1] }
    assert_equal months, months.sort_by { |m| Date.strptime(m, "%b %Y") }
    assert_equal %w[Nov Dec], months.uniq.map { |m| m[0, 3] }
    assert_not plan.end_with?("\n")
    assert_not_includes plan, "Inflow: Ready to Assign"
  end

  test "Plan.csv follows group and sibling reorders while Register.csv and amounts stay unchanged" do
    @groceries.update!(name: "Order groceries")
    needs = @groceries.category_group
    other = @plan.category_groups.create!(name: "Order fixture")
    other.categories.create!(budget: @plan, name: "Last by creation")
    fruit = needs.categories.create!(budget: @plan, name: "Fruit")
    initial = download
    assert PlanOrder.move(@plan, kind: "group", source: other.public_id, before: needs.public_id, direction: nil)
    assert PlanOrder.move(@plan, kind: "category", source: fruit.public_id, before: @groceries.public_id, direction: nil)
    reordered = download
    initial.each_key do |name|
      if name.end_with?("Register.csv")
        assert_equal initial.fetch(name), reordered.fetch(name)
      else
        assert_equal initial.fetch(name).split("\r\n").sort, reordered.fetch(name).split("\r\n").sort
        names = reordered.fetch(name).split("\r\n").filter_map { |line| line[/\A"Dec 2026","(?:Needs|Order fixture): [^"]*","[^"]*","(Last by creation|Fruit|Order groceries)",/, 1] }
        assert_equal [ "Last by creation", "Fruit", "Order groceries" ], names
      end
    end
  end

  test "[reference] a scheduled transaction is included, dated at its next occurrence" do
    st = @plan.scheduled_transactions.create!(account: @checking, date_first: Date.new(2026, 12, 25), date_next: Date.new(2026, 12, 25), frequency: "never", amount: -5_000, category: @groceries)
    assert st.persisted?
    register = download.values.find { |text| text.start_with?('"Account"') }
    assert_includes register.split("\r\n"), %("Checking","","25/12/2026","","Needs: Groceries","Needs","Groceries","",$5.00,$0.00,"Uncleared")
  end

  test "[reference] a closed account keeps its rows and its Closed Account adjustment row" do
    tracking = Account.open!(budget: @plan, attributes: { "name" => "Brokerage", "type" => "otherAsset", "balance" => 50_000 })
    tracking.close!
    assert tracking.reload.closed?
    register = download.values.find { |text| text.start_with?('"Account"') }.split("\r\n")
    assert_includes register, %("Brokerage","","04/12/2026","Manual Balance Adjustment","","","","Closed Account",$50.00,$0.00,"Cleared")
    assert(register.any? { |l| l.start_with?('"Brokerage"') && l.include?("Starting Balance") }, "the closed account's earlier rows stay")
  end

  test "[reference] split lines stay in order, (1/2) before (2/2), within a transaction" do
    attrs = { "account_id" => @checking.public_id, "date" => "2026-03-12", "payee_name" => "Mart", "amount" => -30_000,
              "subtransactions" => [ { "amount" => -10_000, "category_id" => @groceries.public_id }, { "amount" => -20_000, "category_id" => @groceries.public_id } ] }
    @writer.persist_new!(@writer.build(attrs))
    register = download.values.find { |text| text.start_with?('"Account"') }.split("\r\n")
    memos = register.grep(/Split \(/).map { |l| l[/Split \(\d\/\d\)/] }
    assert_equal [ "Split (1/2)", "Split (2/2)" ], memos
  end

  test "[engineering] another user's plan is a 404 for the page and the download" do
    other = User.create!(email_address: "other@example.com", password: "password123")
    plan = PlanLifecycle.create_plan(other, name: "Other plan")
    get users_budget_export_path(plan.public_id)
    assert_response :not_found
    post users_budget_export_path(plan.public_id)
    assert_response :not_found
  end

  test "[reference wording] the sidebar links Export Plan and the page asks before downloading" do
    get users_budget_path(@plan.public_id)
    assert_select "nav[aria-label='Plan navigation'] a[href='#{users_budget_export_path(@plan.public_id)}']", text: "Export Plan"
    assert_select "dialog#export-plan-dialog", count: 0
    get users_budget_export_path(@plan.public_id)
    assert_response :success
    assert_select "p", text: /Your data is just that/
    assert_select "form[action='#{users_budget_export_path(@plan.public_id)}'] button", text: "Export"
    assert_select "a", text: "Cancel"
  end
end
