require "test_helper"

# QIF, OFX and QFX files read into the CSV text CsvImport plans.
# [reference] The simple one-record cases come from issue #62 (IMPORT-QIF-01,
# IMPORT-OFX-01, IMPORT-QFX-01, IMPORT-INVALID-01), observed in the reference
# app for one syntax of each. [engineering] Everything else is this app's own
# choice. Synthetic data only.
class BankFileImportTest < ActiveSupport::TestCase
  setup do
    plan = PlanLifecycle.create_plan(users(:one), name: "Bank file plan")
    @account = plan.accounts.create!(name: "Savings", type: "savings")
  end

  def rows_for(text, filename, date_format: :us)
    converted = BankFileImport.convert(text, filename: filename, date_format: date_format)
    result = CsvImport.plan(converted.csv, account: @account, date_format: :iso)
    [ result.rows.map { |r| [ r.date, r.payee, r.memo, r.amount ] }, converted.problems.map(&:message) ]
  end

  test "[reference] one QIF bank record previews one outflow with its memo" do
    qif = "!Type:Bank\nD11/23/2026\nT-1.23\nPSYNTHETIC SHOP\nMSynthetic memo\n^\n"
    rows, problems = rows_for(qif, "bank.qif")
    assert_equal [ [ Date.new(2026, 11, 23), "SYNTHETIC SHOP", "Synthetic memo", -1_230 ] ], rows
    assert_empty problems
  end

  test "[reference] a QIF record with an invalid date and amount previews no transactions" do
    rows, problems = rows_for("!Type:Bank\nDnot-a-date\nTabc\nPX\n^\n", "bad.qif")
    assert_empty rows
    assert_equal [ "Skipped record 1: the date is missing or not valid and the amount is missing or not valid" ], problems
  end

  test "[engineering] a QIF date follows the chosen date format and reads an apostrophe year" do
    qif = "!Type:Bank\nD23/11'26\nT5.00\nPA\n^\n"
    rows, = rows_for(qif, "eu.qif", date_format: :eu)
    assert_equal [ Date.new(2026, 11, 23) ], rows.map(&:first)
  end

  test "[reference] a simple OFX SGML 1.02 statement previews one outflow" do
    ofx = <<~OFX
      OFXHEADER:100
      DATA:OFXSGML
      VERSION:102

      <OFX>
      <BANKMSGSRSV1><STMTTRNRS><STMTRS><BANKTRANLIST>
      <STMTTRN>
      <TRNTYPE>DEBIT
      <DTPOSTED>20261123120000
      <TRNAMT>-4.56
      <FITID>SYNTHETIC1
      <NAME>SYNTHETIC &amp; CO
      <MEMO>Synthetic memo
      </STMTTRN>
      </BANKTRANLIST></STMTRS></STMTTRNRS></BANKMSGSRSV1>
      </OFX>
    OFX
    rows, problems = rows_for(ofx, "bank.ofx")
    assert_equal [ [ Date.new(2026, 11, 23), "SYNTHETIC & CO", "Synthetic memo", -4_560 ] ], rows
    assert_empty problems
  end

  test "[reference] the same statement as .qfx reads the same way" do
    ofx = "OFXHEADER:100\n<OFX><STMTTRN><DTPOSTED>20261123<TRNAMT>-4.56<FITID>Q1<NAME>Q SHOP<MEMO>m</STMTTRN></OFX>"
    rows, = rows_for(ofx, "bank.qfx")
    assert_equal [ [ Date.new(2026, 11, 23), "Q SHOP", "m", -4_560 ] ], rows
  end

  test "[engineering] OFX transactions without closing tags and XML form both read" do
    ofx = "<OFX><STMTTRN><DTPOSTED>20261123<TRNAMT>-1.00<NAME>A<STMTTRN><DTPOSTED>20261124<TRNAMT>2.00<NAME>B</OFX>"
    rows, = rows_for(ofx, "x.ofx")
    assert_equal [ -1_000, 2_000 ], rows.map(&:last)
    xml = "<OFX><STMTTRN><DTPOSTED>20261123</DTPOSTED><TRNAMT>-3.00</TRNAMT><NAME>C</NAME></STMTTRN></OFX>"
    rows, = rows_for(xml, "y.ofx")
    assert_equal [ [ Date.new(2026, 11, 23), "C", nil, -3_000 ] ], rows
  end

  test "[engineering] a mixed file keeps the valid record and names each skipped one" do
    qif = "!Type:Bank\nD11/23/2026\nT-2.34\nPGood\n^\nD99/99/2026\nT-1.00\nPBad\n^\nD11/24/2026\nTtwelve\nPWorse\n^\n"
    rows, problems = rows_for(qif, "mixed.qif")
    assert_equal [ -2_340 ], rows.map(&:last)
    assert_equal [ "Skipped record 2: the date is missing or not valid", "Skipped record 3: the amount is missing or not valid" ], problems
  end

  test "[engineering] quotes and commas in a payee survive the conversion" do
    qif = "!Type:Bank\nD11/23/2026\nT-1.00\nPSmith, \"Bob\" & Sons\n^\n"
    rows, = rows_for(qif, "q.qif")
    assert_equal "Smith, \"Bob\" & Sons", rows.first[1]
  end

  test "[engineering] a payee that starts with a formula character is still guarded by the CSV import" do
    rows, = rows_for("!Type:Bank\nD11/23/2026\nT-1.00\nP=1+1\n^\n", "f.qif")
    refute_equal "=1+1", rows.first[1]
  end

  test "[reference] an OFX FITID is passed on in a FITID column and read for bank files only" do
    ofx = "<OFX><STMTTRN><DTPOSTED>20261123<TRNAMT>-4.56<FITID>SYN-1<NAME>A<STMTTRN><DTPOSTED>20261123<TRNAMT>-4.56<NAME>B</OFX>"
    converted = BankFileImport.convert(ofx, filename: "x.ofx", date_format: :us)
    assert_equal "Date,Payee,Memo,Amount,FITID", converted.csv.lines.first.chomp
    rows = CsvImport.plan(converted.csv, account: @account, date_format: :iso, bank_file: true).rows
    assert_equal [ "SYN-1", nil ], rows.map(&:fitid)
    assert_equal "FITID:SYN-1", rows.first.import_id
    assert_match(/\ACSV:/, rows.last.import_id)
    # A user's own CSV with a FITID header is not a bank file: the column is not read.
    assert_equal [ nil, nil ], CsvImport.plan(converted.csv, account: @account, date_format: :iso).rows.map(&:fitid)
  end

  test "[engineering] a QIF file has no FITID column" do
    converted = BankFileImport.convert("!Type:Bank\nD11/23/2026\nT-1.00\nPA\n^\n", filename: "a.qif", date_format: :us)
    assert_equal "Date,Payee,Memo,Amount", converted.csv.lines.first.chomp
  end

  test "[engineering] a QIF record uses the U amount when T is absent" do
    qif = "!Type:Bank\nD11/23/2026\nU-7.50\nPUnit\n^\n"
    rows, problems = rows_for(qif, "u.qif")
    assert_equal [ [ Date.new(2026, 11, 23), "Unit", nil, -7_500 ] ], rows
    assert_empty problems
  end

  test "[engineering] an OFX transaction uses PAYEE when NAME is absent" do
    ofx = "<OFX><STMTTRN><DTPOSTED>20261123<TRNAMT>-2.00<PAYEE>Payee Only<MEMO>Synthetic memo</STMTTRN></OFX>"
    rows, problems = rows_for(ofx, "payee.ofx")
    assert_equal [ [ Date.new(2026, 11, 23), "Payee Only", "Synthetic memo", -2_000 ] ], rows
    assert_empty problems
  end

  test "[engineering] a fractional-cent amount is skipped with its reason" do
    qif = "!Type:Bank\nD11/23/2026\nT-1.234\nPThree\n^\n"
    rows, problems = rows_for(qif, "fractional-cent.qif")
    assert_empty rows
    assert_equal [ "Skipped record 1: the amount has more than two decimals" ], problems
  end

  test "bank_file? goes by extension or content" do
    assert BankFileImport.bank_file?("a.QFX", "")
    assert BankFileImport.bank_file?("a.txt", "!Type:Bank\n")
    refute BankFileImport.bank_file?("a.csv", "Date,Payee\n")
  end
end
