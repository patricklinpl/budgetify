require "test_helper"

# CSV import planning: parsing and duplicate matching only, nothing is written.
# [reference] Columns Date, Payee, Memo, Outflow, Inflow, the options, the
# ten-day match on exact amounts, and skipping exact date and amount repeats come
# from YNAB's File-Based Import help page; they were not observed in the
# reference app. [engineering] Everything else (header names, date format
# choice, import id, nearest match) is this app's own choice. Synthetic data.
class CsvImportTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Import plan")
    @account = @plan.accounts.create!(name: "Checking", type: "checking")
    @day = Date.new(2026, 10, 15)
  end

  def plan(text, **options)
    CsvImport.plan(text, account: @account, date_format: :iso, **options)
  end

  def enter!(amount, date, **extra)
    @plan.transactions.create!({ account: @account, date: date, amount: amount, cleared: "uncleared" }.merge(extra))
  end

  test "[reference] columns map to Date, Payee, Memo, Outflow and Inflow by header name" do
    result = plan("Date,Payee,Memo,Outflow,Inflow\n2026-10-15,Cafe,Latte,4.50,\n2026-10-16,Employer,Pay,,100.00\n")
    assert_equal [ [ @day, "Cafe", "Latte", -4_500 ], [ @day + 1, "Employer", "Pay", 100_000 ] ], result.rows.map { |r| [ r.date, r.payee, r.memo, r.amount ] }
    assert_empty result.problems
    assert_equal({ new: 2 }, result.counts)
  end

  test "[reference] no header row reads the columns in the documented order" do
    result = plan("2026-10-15,Cafe,Latte,4.50,\n", no_header: true)
    assert_equal [ -4_500 ], result.rows.map(&:amount)
    assert_equal [ 1 ], result.rows.map(&:line)
  end

  test "[reference] swap inflow and outflow flips every sign" do
    result = plan("Date,Payee,Memo,Outflow,Inflow\n2026-10-15,Cafe,,4.50,\n", swap: true)
    assert_equal [ 4_500 ], result.rows.map(&:amount)
  end

  test "[engineering] bank style header names, quotes, thousands separators and CRLF" do
    text = "Transaction Date,Description,Debit,Credit\r\n2026-10-15,\"Cafe, Main St\",\"$1,234.50\",\r\n"
    result = plan(text)
    assert_equal [ [ "Cafe, Main St", -1_234_500 ] ], result.rows.map { |r| [ r.payee, r.amount ] }
  end

  test "[engineering] the date format is explicit, and a row that does not fit it is reported, not guessed" do
    text = "Date,Payee,Outflow,Inflow\n10/15/2026,Cafe,4.50,\n2026-10-15,Other,1.00,\n"
    iso = plan(text)
    assert_equal [ "Other" ], iso.rows.map(&:payee)
    assert_equal [ 2 ], iso.problems.map(&:line)
    us = CsvImport.plan(text, account: @account, date_format: :us)
    assert_equal [ @day ], us.rows.map(&:date)
    assert_equal [ 3 ], us.problems.map(&:line)
    assert_raises(ArgumentError) { CsvImport.plan(text, account: @account, date_format: :guess) }
  end

  test "[engineering] an amount that is not a plain number is a problem on its line" do
    result = plan("Date,Payee,Outflow,Inflow\n2026-10-15,Cafe,abc,\n2026-10-16,Shop,1.0005,\n2026-10-17,Ok,2.00,\n")
    assert_equal [ 2, 3 ], result.problems.map(&:line)
    assert_equal [ -2_000 ], result.rows.map(&:amount)
  end

  test "[engineering] a file with no date column or no amount column plans nothing" do
    assert_match(/date/, plan("Payee,Outflow\nCafe,1.00\n").problems.first.message)
    assert_match(/amount/, plan("Date,Payee\n2026-10-15,Cafe\n").problems.first.message)
  end

  test "[reference] an exact amount within ten days matches a manual entry, eleven days does not" do
    near = enter!(-4_500, @day + 10)
    far = enter!(-7_000, @day + 11)
    result = plan("Date,Payee,Outflow,Inflow\n2026-10-15,Cafe,4.50,\n2026-10-15,Shop,7.00,\n")
    assert_equal %i[matched new], result.rows.map(&:status)
    assert_equal near, result.rows.first.matched_transaction
    assert_nil result.rows.last.matched_transaction
    assert far.persisted?
  end

  test "[reference] a different amount never matches, even on the same day" do
    enter!(-4_501, @day)
    assert_equal %i[new], plan("Date,Payee,Outflow,Inflow\n2026-10-15,Cafe,4.50,\n").rows.map(&:status)
  end

  test "[engineering] the nearest manual entry wins and each one matches a single row" do
    far = enter!(-4_500, @day + 6)
    near = enter!(-4_500, @day + 2)
    result = plan("Date,Payee,Outflow,Inflow\n2026-10-15,A,4.50,\n2026-10-15,B,4.50,\n2026-10-15,C,4.50,\n")
    assert_equal %i[matched matched new], result.rows.map(&:status)
    assert_equal [ near, far ], result.rows.first(2).map(&:matched_transaction)
  end

  test "[reference] a row with the same date and amount as one already imported is matched once" do
    enter!(-4_500, @day, import_id: "CSV:-4500:2026-10-15:1")
    result = plan("Date,Payee,Outflow,Inflow\n2026-10-15,Cafe,4.50,\n2026-10-15,Cafe again,4.50,\n")
    assert_equal %i[matched new], result.rows.map(&:status)
  end

  test "[reference] CSV reimports a deleted occurrence and matches the surviving occurrence" do
    enter!(-4_500, @day, import_id: "CSV:-4500:2026-10-15:1", deleted: true)
    survivor = enter!(-4_500, @day, import_id: "CSV:-4500:2026-10-15:2")
    csv = "Date,Payee,Outflow,Inflow\n2026-10-15,Cafe,4.50,\n2026-10-15,Shop,4.50,\n"
    first, second = plan(csv).rows
    assert first.writes?
    assert_equal survivor, second.matched_transaction
    assert_not second.writes?
    assert_equal %i[skipped skipped], plan(csv, bank_file: true).rows.map(&:status)
  end

  test "[engineering] a manual entry on the same day and amount is a match, not a skip" do
    manual = enter!(-4_500, @day)
    row = plan("Date,Payee,Outflow,Inflow\n2026-10-15,Cafe,4.50,\n").rows.first
    assert_equal :matched, row.status
    assert_equal manual, row.matched_transaction
  end

  test "[engineering] repeated rows in the file get their own import ids" do
    ids = plan("Date,Payee,Outflow,Inflow\n2026-10-15,A,4.50,\n2026-10-15,B,4.50,\n").rows.map(&:import_id)
    assert_equal [ "CSV:-4500:2026-10-15:1", "CSV:-4500:2026-10-15:2" ], ids
  end

  test "[reference] rows before the account start date can be left out" do
    @account.update_columns(balance: 0)
    enter!(0, @day, opening_balance: true, cleared: "cleared")
    text = "Date,Payee,Outflow,Inflow\n2026-10-01,Old,1.00,\n2026-10-20,New,2.00,\n"
    assert_equal [ true, false ], plan(text).rows.map(&:before_start)
    assert_equal [ @day + 5 ], plan(text, include_before_start: false).rows.map(&:date)
  end

  test "[engineering] planning writes nothing" do
    enter!(-4_500, @day)
    before = [ @plan.transactions.count, @plan.transactions.sum(:amount), @plan.transactions.where.not(matched_transaction_id: nil).count ]
    plan("Date,Payee,Outflow,Inflow\n2026-10-15,Cafe,4.50,\n")
    assert_equal before, [ @plan.transactions.count, @plan.transactions.sum(:amount), @plan.transactions.where.not(matched_transaction_id: nil).count ]
  end

  def amounts(outflow, inflow = "")
    result = plan("Date,Payee,Outflow,Inflow\n2026-10-15,Cafe,#{outflow},#{inflow}\n")
    [ result.rows.map(&:amount), result.problems.map(&:message) ]
  end

  test "[engineering] a comma is a thousands separator only in groups of three digits" do
    assert_equal [ [ -1_234_000 ], [] ], amounts("\"1,234\"")
    assert_equal [ [ -12_345_600 ], [] ], amounts("\"12,345.60\"")
    assert_equal [ [], [ "Outflow is not a plain number" ] ], amounts("\"12,34\"")
    assert_equal [ [], [ "Outflow is not a plain number" ] ], amounts("\"1,23\"")
    assert_equal [ [], [ "Outflow is not a plain number" ] ], amounts("\"1,2345\"")
    assert_equal [ [ 1_234_500 ], [] ], amounts("", "\"$1,234.50\"")
  end

  test "[engineering] exactly three digits after the decimal mark are ambiguous and reported in both formats" do
    ambiguous = "Outflow has three digits after the decimal mark, which may be a thousands separator. Check the amount format"
    assert_equal [ [], [ ambiguous ] ], amounts("1.234")
    assert_equal [ [], [ ambiguous ] ], amounts("\"$12,345.678\"")
    assert_equal [ [ -1_234_000 ], [] ], amounts("\"1,234\""), "a comma group of three is a thousands separator in the point format"
    assert_equal [ [ -1_230 ], [] ], amounts("1.23")
    assert_equal [ [ -1_200 ], [] ], amounts("1.2")
    comma = ->(text) { r = CsvImport.plan("Date,Payee,Outflow,Inflow\n2026-10-15,Cafe,#{text},\n", account: @account, date_format: :iso, amount_format: :comma); [ r.rows.map(&:amount), r.problems.map(&:message) ] }
    assert_equal [ [], [ ambiguous ] ], comma.call("\"1,234\"")
    assert_equal [ [ -1_234_000 ], [] ], comma.call("1.234"), "a point group of three is a thousands separator in the comma format"
    assert_equal [ [ -1_234_500 ], [] ], comma.call("\"1.234,50\"")
  end

  test "[engineering] a negative or parenthesised amount is reported, never turned into the opposite sign" do
    assert_equal [ [], [ "Outflow is negative, which is not read" ] ], amounts("-4.50")
    assert_equal [ [], [ "Inflow is negative, which is not read" ] ], amounts("", "-4.50")
    assert_equal [ [], [ "Outflow is in parentheses, which is not read" ] ], amounts("(4.50)")
    assert_equal [ [], [ "Outflow is negative, which is not read" ] ], amounts("-$4.50")
    assert_equal [ [ -4_500 ], [] ], amounts("+4.50")
  end

  test "[engineering] both cells blank, or both with an amount, is reported" do
    assert_equal [ [], [ "No amount in the Outflow or Inflow cell" ] ], amounts("", "")
    assert_equal [ [], [ "Both Outflow and Inflow have an amount" ] ], amounts("4.50", "4.50")
    assert_equal [ [ -4_500 ], [] ], amounts("4.50", "0.00")
    assert_equal [ [ 0 ], [] ], amounts("0.00", "")
  end

  test "[engineering] an unterminated quote is reported and nothing after it is read" do
    result = plan("Date,Payee,Outflow,Inflow\n2026-10-15,\"Cafe,4.50,\n2026-10-16,Shop,1.00,\n")
    assert_empty result.rows
    assert_match(/never closed/, result.problems.first.message)
  end

  test "[engineering] invalid UTF-8 and oversized text are reported, not raised" do
    bad = "Date,Payee,Outflow,Inflow\n2026-10-15,Caf\xE9,4.50,\n".b
    result = plan(bad)
    assert_empty result.rows
    assert_match(/not valid UTF-8/, result.problems.first.message)
    assert_equal 1, plan("Date,Payee,Outflow,Inflow\n2026-10-15,Caf\u00E9,4.50,\n".b).rows.size
    big = "x" * (CsvImport::MAX_BYTES + 1)
    assert_match(/larger than/, plan(big).problems.first.message)
  end

  test "[engineering] a byte order mark at the start of the file is ignored" do
    assert_equal [ -4_500 ], plan("\uFEFFDate,Payee,Outflow,Inflow\n2026-10-15,Cafe,4.50,\n").rows.map(&:amount)
  end

  test "[engineering] a two-digit year is reported, not read as year 26" do
    us = CsvImport.plan("Date,Payee,Outflow,Inflow\n10/15/26,Cafe,4.50,\n10/15/2026,Ok,1.00,\n", account: @account, date_format: :us)
    assert_equal [ @day ], us.rows.map(&:date)
    assert_equal [ 2 ], us.problems.map(&:line)
    iso = plan("Date,Payee,Outflow,Inflow\n26-10-15,Cafe,4.50,\n")
    assert_empty iso.rows
    assert_equal 1, iso.problems.size
  end

  test "[engineering] the comma amount format reads a decimal comma and a point thousands separator" do
    text = "Date,Payee,Outflow,Inflow\n2026-10-15,A,\"12,34\",\n2026-10-15,B,\"1.234,50\",\n2026-10-15,C,\"1,234\",\n"
    result = CsvImport.plan(text, account: @account, date_format: :iso, amount_format: :comma)
    assert_equal [ -12_340, -1_234_500 ], result.rows.map(&:amount)
    assert_equal [ "Outflow has three digits after the decimal mark, which may be a thousands separator. Check the amount format" ], result.problems.map(&:message)
    assert_equal [ 4 ], result.problems.map(&:line)
    assert_raises(ArgumentError) { CsvImport.plan(text, account: @account, date_format: :iso, amount_format: :other) }
  end

  test "[engineering] the row cap is enforced at the limit" do
    ok = Array.new(CsvImport::MAX_ROWS) { "2026-10-17,P,,1.00," }.join("\n")
    assert_equal CsvImport::MAX_ROWS, plan("Date,Payee,Memo,Outflow,Inflow\n#{ok}\n").rows.size
    over = plan("Date,Payee,Memo,Outflow,Inflow\n#{ok}\n2026-10-17,P,,1.00,\n")
    assert_empty over.rows
    assert_match(/more than 5000 rows/, over.problems.first.message)
  end

  test "[engineering] every row has a reason" do
    enter!(-4_500, @day)
    enter!(-9_000, @day, import_id: "CSV:-9000:2026-10-15:1")
    rows = plan("Date,Payee,Outflow,Inflow\n2026-10-15,A,4.50,\n2026-10-15,B,9.00,\n2026-10-15,C,1.00,\n").rows
    assert_equal [ :matched, :matched, :new ], rows.map(&:status)
    assert rows.all? { |r| r.reason.present? }
  end

  test "[engineering] a single signed Amount column reads positive as inflow and negative as outflow" do
    result = plan("Date,Payee,Memo,Amount\n2026-10-15,Cafe,Latte,-4.50\n2026-10-16,Employer,Pay,100.00\n2026-10-17,Shop,,+2.00\n")
    assert_equal [ -4_500, 100_000, 2_000 ], result.rows.map(&:amount)
    assert_empty result.problems
    assert_equal 3, result.mapping[:amount]
  end

  test "[engineering] the swap option flips a signed Amount column" do
    result = plan("Date,Payee,Amount\n2026-10-15,Cafe,-4.50\n", swap: true)
    assert_equal [ 4_500 ], result.rows.map(&:amount)
  end

  test "[engineering] an Amount column is ignored when Outflow or Inflow columns exist" do
    result = plan("Date,Payee,Amount,Outflow,Inflow\n2026-10-15,Cafe,99.00,4.50,\n")
    assert_equal [ -4_500 ], result.rows.map(&:amount)
    assert_not result.mapping.key?(:amount)
  end

  test "[engineering] signed Amount problems: empty, parentheses, text and three decimal digits" do
    result = plan("Date,Payee,Amount\n2026-10-15,A,\n2026-10-16,B,(4.50)\n2026-10-17,C,abc\n2026-10-18,D,-1.234\n2026-10-19,E,--5\n")
    assert_empty result.rows
    assert_equal [ "No amount in the Amount cell", "Amount is in parentheses, which is not read", "Amount is not a plain number",
      "Amount has three digits after the decimal mark, which may be a thousands separator. Check the amount format", "Amount is negative, which is not read" ], result.problems.map(&:message)
  end

  test "[engineering] a file with no amount column of any kind is refused" do
    result = plan("Date,Payee\n2026-10-15,Cafe\n")
    assert_equal [ "No column found for amount" ], result.problems.map(&:message)
  end

  test "[engineering] column choices replace the detected columns" do
    csv = "Date,Name,Notes,Outflow,Inflow\n2026-10-15,Cafe,Latte,4.50,\n"
    result = plan(csv, overrides: { payee: 2, memo: 1 })
    assert_equal [ "Latte", "Cafe" ], [ result.rows.first.payee, result.rows.first.memo ]
    assert_equal 2, result.mapping[:payee]
  end

  test "[engineering] a column choice can name a column the header does not" do
    result = plan("When,Who,What,Out,In\n2026-10-15,Cafe,Latte,4.50,\n", overrides: { date: 0, payee: 1, memo: 2, outflow: 3, inflow: 4 })
    assert_empty result.problems
    assert_equal [ @day, "Cafe", "Latte", -4_500 ], result.rows.map { |r| [ r.date, r.payee, r.memo, r.amount ] }.first
  end

  test "[engineering] Not used leaves an optional field out, and date cannot be left out" do
    csv = "Date,Payee,Memo,Outflow,Inflow\n2026-10-15,Cafe,Latte,4.50,\n"
    result = plan(csv, overrides: { memo: :none, date: :none })
    assert_nil result.rows.first.memo
    assert_equal @day, result.rows.first.date
  end

  test "[engineering] a column that does not exist, or one column for two fields, is reported and nothing is previewed" do
    csv = "Date,Payee,Memo,Outflow,Inflow\n2026-10-15,Cafe,Latte,4.50,\n"
    missing = plan(csv, overrides: { payee: 7 })
    assert_empty missing.rows
    assert_equal [ "Column 8 does not exist: the file has 5 columns" ], missing.problems.map(&:message)
    twice = plan(csv, overrides: { payee: 1, memo: 1 })
    assert_empty twice.rows
    assert_equal [ "One column is chosen for more than one field" ], twice.problems.map(&:message)
  end

  test "[engineering] choosing the Amount column replaces detected Outflow and Inflow columns, and the reverse" do
    csv = "Date,Payee,Outflow,Inflow,Total\n2026-10-15,Cafe,9.00,,-4.50\n"
    signed = plan(csv, overrides: { amount: 4 })
    assert_equal [ -4_500 ], signed.rows.map(&:amount)
    split = plan("Date,Payee,Amount,Out,In\n2026-10-15,Cafe,99.00,4.00,\n", overrides: { outflow: 3, inflow: 4 })
    assert_equal [ -4_000 ], split.rows.map(&:amount)
    assert_not split.mapping.key?(:amount)
  end

  test "[engineering] a choice that lands on a column another field was detected at is reported" do
    csv = "Date,Payee,Memo,Outflow,Inflow\n2026-10-15,Cafe,Latte,4.50,\n"
    result = plan(csv, overrides: { payee: 3 })
    assert_empty result.rows
    assert_equal [ "One column is chosen for more than one field" ], result.problems.map(&:message)
  end

  test "[engineering] choosing Amount together with Outflow or Inflow is reported" do
    csv = "Date,Payee,Memo,Outflow,Inflow\n2026-10-15,Cafe,Latte,4.50,\n"
    result = plan(csv, overrides: { amount: 3, outflow: 4 })
    assert_empty result.rows
    assert_equal [ "Amount cannot be chosen together with Outflow or Inflow. Choose one way to read amounts" ], result.problems.map(&:message)
  end

  test "[engineering] column choices make a file without a header row readable by position" do
    result = plan("2026-10-15,x,Latte,Cafe,4.50,\n", no_header: true, overrides: { payee: 3, memo: 2, outflow: 4, inflow: 5 })
    assert_equal [ "Cafe", "Latte", -4_500 ], [ result.rows.first.payee, result.rows.first.memo, result.rows.first.amount ]
  end

  def categorized!(payee_name, category, count: 1, date: @day - 30)
    payee = @plan.payees.find_or_create_by!(name: payee_name)
    count.times { |i| @plan.transactions.create!(account: @account, date: date + i, amount: -1_000 - i, cleared: "uncleared", payee: payee, category: category) }
    payee
  end

  def two_categories = @plan.categories.not_deleted.where(internal: false).where(payment_account_id: nil).limit(2).to_a

  test "[engineering] a new row gets the payee's usual category: the one used most often" do
    one, two = two_categories
    categorized!("Corner Cafe", one, count: 1)
    categorized!("Corner Cafe", two, count: 2, date: @day - 60)
    result = plan("Date,Payee,Memo,Outflow,Inflow\n2026-10-15,corner cafe,,4.50,\n")
    assert_equal two.id, result.rows.first.category.id
    assert_equal "Corner Cafe", result.rows.first.payee
  end

  test "[engineering] a payee with no categorized history gets no category" do
    result = plan("Date,Payee,Memo,Outflow,Inflow\n2026-10-15,Brand New Shop,,4.50,\n")
    assert_nil result.rows.first.category
  end

  test "[reference] bank payee text is cleaned up; [engineering] the cleanup rules are this app's own" do
    result = plan("Date,Payee,Memo,Outflow,Inflow\n2026-10-15,STARBUCKS COFFEE #3562 9876543210,,4.50,\n2026-10-16,  corner   cafe  ,,2.00,\n")
    assert_equal [ "Starbucks Coffee", "corner cafe" ], result.rows.map(&:payee)
    assert_equal "STARBUCKS COFFEE #3562 9876543210", result.rows.first.payee_original
  end

  test "[engineering] short all-capital names, names with an ampersand and short number groups are left as written" do
    names = [ "IKEA", "H&M", "AT&T", "CVS PHARMACY", "Studio 360", "AREA 51", "SHELL 4412" ]
    csv = "Date,Payee,Memo,Outflow,Inflow\n" + names.each_with_index.map { |n, i| "2026-10-#{10 + i},#{n},,#{i + 1}.00," }.join("\n") + "\n"
    assert_equal names, plan(csv).rows.map(&:payee)
  end

  test "[reference] a payee the user renamed on an earlier import is remembered for the same bank text" do
    one, = two_categories
    renamed = @plan.payees.create!(name: "Starbucks")
    @plan.transactions.create!(account: @account, date: @day - 20, amount: -3_000, cleared: "uncleared", payee: renamed, category: one,
      import_payee_name: "STARBUC", import_payee_name_original: "STARBUCKS #3562")
    result = plan("Date,Payee,Memo,Outflow,Inflow\n2026-10-15,STARBUCKS #3562,,4.50,\n")
    assert_equal [ "Starbucks", one.id ], [ result.rows.first.payee, result.rows.first.category.id ]
  end

  test "[reference] a row matched to a transaction the user entered is not changed" do
    one, = two_categories
    categorized!("Cafe", one)
    enter!(-4_500, @day, memo: "mine")
    result = plan("Date,Payee,Memo,Outflow,Inflow\n2026-10-15,CAFE #12,card,4.50,\n")
    row = result.rows.first
    assert_equal :matched, row.status
    assert_equal [ "CAFE #12", nil, nil ], [ row.payee, row.category, row.payee_original ]
  end

  test "[engineering] on a tie the category used latest wins" do
    one, two = two_categories
    categorized!("Corner Cafe", two, count: 2, date: @day - 90)
    categorized!("Corner Cafe", one, count: 2, date: @day - 30)
    assert_equal one.id, plan("Date,Payee,Memo,Outflow,Inflow\n2026-10-15,Corner Cafe,,4.50,\n").rows.first.category.id
  end

  test "[engineering] a hidden, deleted or hidden-group category is passed over for the next candidate" do
    two, = two_categories
    one = @plan.categories.not_deleted.where(internal: false, payment_account_id: nil).where.not(category_group_id: two.category_group_id).first
    categorized!("Corner Cafe", one, count: 1, date: @day - 90)
    categorized!("Corner Cafe", two, count: 3, date: @day - 60)
    csv = "Date,Payee,Memo,Outflow,Inflow\n2026-10-15,Corner Cafe,,4.50,\n"
    assert_equal two.id, plan(csv).rows.first.category.id
    two.update!(hidden: true)
    assert_equal one.id, plan(csv).rows.first.category.id
    two.update!(hidden: false, deleted: true)
    assert_equal one.id, plan(csv).rows.first.category.id
    two.update!(deleted: false)
    two.category_group.update!(hidden: true)
    assert_equal one.id, plan(csv).rows.first.category.id
    one.update!(hidden: true)
    assert_nil plan(csv).rows.first.category
  end

  test "[engineering] planning a large file with many distinct payees uses a bounded number of queries" do
    one, = two_categories
    30.times { |i| categorized!("Shop #{i}", one) }
    lines = (1..5_000).map { |i| "2026-10-15,STORE NUMBER #{i} PAYEE,,#{(i % 90) + 1}.#{format('%02d', i % 100)}," }
    count = 0
    counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
      result = plan("Date,Payee,Memo,Outflow,Inflow\n" + lines.join("\n") + "\n")
      assert_equal 5_000, result.rows.size
    end
    assert_operator count, :<, 60, "planning used #{count} queries"
  end

  test "[engineering] a payee or memo that starts with a formula character gets a leading apostrophe" do
    result = plan("Date,Payee,Memo,Outflow,Inflow\n2026-10-15,=SUM(A1),+1 note,4.50,\n2026-10-16,@cmd,fine - ok,2.00,\n2026-10-17,-Refund,,,3.00\n")
    assert_equal [ [ "'=SUM(A1)", "'+1 note", true ], [ "'@cmd", "fine - ok", true ], [ "'-Refund", nil, true ] ], result.rows.map { |r| [ r.payee, r.memo, r.guarded ] }
  end

  test "[engineering] ordinary payee and memo text is left alone" do
    result = plan("Date,Payee,Memo,Outflow,Inflow\n2026-10-15,Cafe,Latte 2=1,4.50,\n")
    assert_equal [ "Cafe", "Latte 2=1", false ], [ result.rows.first.payee, result.rows.first.memo, result.rows.first.guarded ]
  end

  test "[engineering] the formula guard also applies when a signed Amount column is mapped" do
    result = plan("Date,Payee,Memo,Amount\n2026-10-15,=SUM(A1),fee @bank,-4.50\n")
    assert_equal [ "'=SUM(A1)", "fee @bank", true ], [ result.rows.first.payee, result.rows.first.memo, result.rows.first.guarded ]
  end

  test "[engineering] quotes: a doubled quote, a comma and a line break inside quotes, and a quote at the end of the file" do
    text = "Date,Payee,Memo,Outflow,Inflow\r\n2026-10-15,\"The \"\"Big\"\" Cafe, Main\",\"line one\nline two\",4.50,\r\n2026-10-16,\"End\",,1.00,"
    rows = plan(text).rows
    assert_equal [ "The \"Big\" Cafe, Main", "End" ], rows.map(&:payee)
    assert_equal "line one\nline two", rows.first.memo
    assert_empty plan(text).problems
  end

  # #417 payee renaming rules on import. [reference] fixtures/undocumented/payees/renaming_rule/import_applies_rule.json
  def ruled_store!
    store = categorized!("AUD Store", two_categories.first, count: 2)
    store.rename_rules.create!(operator: "contains", text: "AUD Import Store")
    store
  end

  test "[reference] a renaming rule gives the new row its payee and that payee's usual category" do
    store = ruled_store!
    row = plan("Date,Payee,Memo,Outflow,Inflow\n2026-10-15,Aud Import Store,,4.50,\n").rows.first
    assert_equal [ "AUD Store", two_categories.first.id, "Aud Import Store" ], [ row.payee, row.category&.id, row.payee_original ]
    assert_equal store.name, row.payee
  end

  test "[engineering] a rule beats the remembered payee and the cleaned name" do
    ruled_store!
    other = @plan.payees.create!(name: "Remembered")
    enter!(-1_000, @day - 5, payee: other, import_id: "CSV:old", import_payee_name_original: "Aud Import Store")
    assert_equal "AUD Store", plan("Date,Payee,Memo,Outflow,Inflow\n2026-10-15,Aud Import Store,,4.50,\n").rows.first.payee
  end

  test "[engineering] without a rule the payee is unchanged" do
    categorized!("AUD Store", two_categories.first)
    row = plan("Date,Payee,Memo,Outflow,Inflow\n2026-10-15,Aud Import Store,,4.50,\n").rows.first
    assert_equal "Aud Import Store", row.payee
    assert_nil row.category
  end

  test "[engineering] a bank file goes through the same rule" do
    ruled_store!
    qif = "!Type:Bank\nD10/15/2026\nT-4.50\nPAud Import Store\n^\n"
    converted = BankFileImport.convert(qif, filename: "a.qif", date_format: :us)
    row = CsvImport.plan(converted.csv, account: @account, date_format: :iso, bank_file: true).rows.first
    assert_equal [ "AUD Store", two_categories.first.id ], [ row.payee, row.category&.id ]
  end

  test "[engineering] #483 a file line whose payee is a transfer payee imports nothing and names the line" do
    @plan.accounts.create!(name: "Savings", type: "savings")
    csv = "Date,Payee,Memo,Outflow,Inflow\n2026-10-15,Cafe,,1.00,\n2026-10-16,Transfer : Savings,,4.50,\n"
    draft = ImportDraft.create!(user: @user, budget: @plan, account: @account, filename: "a.csv", data: csv, settings_json: { date_format: "iso", amount_format: "point" }.to_json)
    digest = CsvImportCommit.digest(CsvImport.plan(csv, account: @account, date_format: :iso, amount_format: :point))
    history = UndoHistory.new(user: @user, budget: @plan, session_key: "s", token: "t")
    error = assert_raises(CsvImportCommit::Refused) do
      CsvImportCommit.new(budget: @plan, account: @account, draft: draft, user: @user, history: history, digest: digest).call
    end
    assert_match(/Line 3: .*cannot make a transfer.*Nothing was imported/, error.message)
    assert_equal 0, @plan.transactions.where(account: @account).not_deleted.count
  end

  test "[engineering] a re-import matches by import id, not by the payee name, and adds no duplicates" do
    ruled_store!
    csv = "Date,Payee,Memo,Outflow,Inflow\n2026-10-15,Aud Import Store,,4.50,\n"
    settings = { date_format: "iso", amount_format: "point" }
    draft = ImportDraft.create!(user: @user, budget: @plan, account: @account, filename: "a.csv", data: csv, settings_json: settings.to_json)
    digest = CsvImportCommit.digest(CsvImport.plan(csv, account: @account, date_format: :iso, amount_format: :point))
    history = UndoHistory.new(user: @user, budget: @plan, session_key: "s", token: "t")
    CsvImportCommit.new(budget: @plan, account: @account, draft: draft, user: @user, history: history, digest: digest).call
    saved = @plan.transactions.find_by!(import_id: "CSV:-4500:2026-10-15:1")
    assert_equal [ "AUD Store", "Aud Import Store", two_categories.first.id ], [ saved.payee.name, saved.import_payee_name_original, saved.category_id ]
    saved.payee.update!(name: "Renamed Store")
    again = plan(csv)
    assert_equal({ already_imported: 1 }, again.counts)
    assert_equal 1, @plan.transactions.where(import_id: "CSV:-4500:2026-10-15:1").count
  end

  # [reference: fixtures/undocumented/payees/renaming_rule/import_applies_rule.json,
  # register/file_import/csv_reimport_duplicates.json] Dates moved to this test's month.
  test "[reference] reimporting after deleting one imported row adds only that row, with the rule" do
    ruled_store!
    csv = "Date,Payee,Memo,Outflow,Inflow\n2026-10-14,AUD Import Store,AUD import 1,12.50,\n" \
          "2026-10-15,AUD Import Cafe,AUD import 2,4.25,\n2026-10-15,AUD Import Refund,AUD import 3,,7.00\n"
    commit = lambda do
      settings = { date_format: "iso", amount_format: "point" }
      draft = ImportDraft.create!(user: @user, budget: @plan, account: @account, filename: "aud_g1.csv", data: csv, settings_json: settings.to_json)
      digest = CsvImportCommit.digest(CsvImport.plan(csv, account: @account, date_format: :iso, amount_format: :point))
      history = UndoHistory.new(user: @user, budget: @plan, session_key: "s", token: "t")
      CsvImportCommit.new(budget: @plan, account: @account, draft: draft, user: @user, history: history, digest: digest).call
    end
    commit.call
    assert_equal({ already_imported: 3 }, plan(csv).counts)
    live = -> { @plan.transactions.not_deleted.where(account: @account).where("import_id LIKE 'CSV:%'") }
    live.call.find_by!(amount: -12_500).update!(deleted: true)

    again = plan(csv)
    assert_equal [ [ :new, false ], [ :matched, true ], [ :matched, true ] ], again.rows.map { |r| [ r.status, !!r.already_imported ] }
    assert_equal [ "AUD Store", two_categories.first.id ], [ again.rows.first.payee, again.rows.first.category&.id ]
    commit.call
    store = live.call.find_by!(amount: -12_500)
    assert_equal [ "AUD Store", "AUD Import Store", two_categories.first.id, "CSV:-12500:2026-10-14:1" ], [ store.payee.name, store.import_payee_name_original, store.category_id, store.import_id ]
    assert_equal 3, live.call.count

    assert_equal({ already_imported: 3 }, plan(csv).counts)
  end

  test "legacy exact names preserve rule owner" do
    first = @plan.payees.create!(name: "AUD Store")
    second = @plan.payees.create!(name: "AUD Store 2")
    second.update_column(:name, first.name)
    rule = second.rename_rules.create!(operator: "contains", text: "Import")
    assert_equal second.id, PayeeRenameRule::Matcher.new(@plan).payee_for("Aud Import Store").id
    csv = "Date,Payee,Memo,Outflow,Inflow\n2026-10-15,Aud Import Store,,4.50,\n"
    settings = { date_format: "iso", amount_format: "point" }
    draft = ImportDraft.create!(user: @user, budget: @plan, account: @account, filename: "a.csv", data: csv, settings_json: settings.to_json)
    digest = CsvImportCommit.digest(CsvImport.plan(csv, account: @account, date_format: :iso, amount_format: :point))
    rule.update!(payee: first)
    assert_not_equal digest, CsvImportCommit.digest(CsvImport.plan(csv, account: @account, date_format: :iso, amount_format: :point))
    rule.update!(payee: second)
    history = UndoHistory.new(user: @user, budget: @plan, session_key: "s", token: "t")
    CsvImportCommit.new(budget: @plan, account: @account, draft: draft, user: @user, history: history, digest: digest).call
    saved = @plan.transactions.find_by!(import_id: "CSV:-4500:2026-10-15:1")
    assert_equal second.id, saved.payee_id
    assert_equal "Aud Import Store", saved.import_payee_name_original
  end
end
