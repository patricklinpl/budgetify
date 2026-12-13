require "test_helper"

# QIF, OFX and QFX files through the same preview and confirm steps as a CSV.
# [reference] Issue #62 IMPORT-QIF-01, IMPORT-OFX-01 and IMPORT-QFX-01: one simple
# record previews and imports as one cleared, unapproved, uncategorized row; Payee and
# Memo can be swapped and Memo left out; a repeat is not added again. Savings starts
# at $45.00 as in the issue. [engineering] The wording and the skipped-record list
# are this app's own. Synthetic data.
class BankFileImportFlowTest < ActionDispatch::IntegrationTest
  TURBO = { "X-Turbo-Request-Id" => "t" }.freeze

  setup do
    @user = User.create!(email_address: "bankfile@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Bank file plan")
    @account = Account.open!(budget: @budget, attributes: { "name" => "Savings", "type" => "savings", "balance" => 45_000 })
  end

  def preview(text, filename, **params)
    file = Rack::Test::UploadedFile.new(StringIO.new(text), "application/octet-stream", original_filename: filename)
    post users_budget_account_import_preview_path(@budget.public_id, @account.public_id), params: { file: file, date_format: "us" }.merge(params), headers: TURBO
  end

  def confirm
    form = { draft: css_select("form.import-confirm input[name=draft]").first["value"], digest: css_select("form.import-confirm input[name=digest]").first["value"] }
    post users_budget_account_import_confirm_path(@budget.public_id, @account.public_id), params: form, headers: TURBO
  end

  def live = @budget.transactions.not_deleted.where(account: @account)

  def imported = live.where(opening_balance: false)

  def balances
    @account.reload
    [ @account.balance, @account.cleared_balance, @account.uncleared_balance ]
  end

  QIF = "!Type:Bank\nD11/23/2026\nT-1.23\nPSYNTHETIC PAYEE\nMSynthetic memo\n^\n".freeze

  def ofx(fitid:, amount: "-4.56", date: "20261123", name: "SYNTHETIC SHOP", memo: "Synthetic memo")
    "OFXHEADER:100\nDATA:OFXSGML\nVERSION:102\n\n<OFX><BANKMSGSRSV1><STMTTRNRS><STMTRS><BANKTRANLIST>\n" \
      "<STMTTRN><TRNTYPE>DEBIT<DTPOSTED>#{date}<TRNAMT>#{amount}<FITID>#{fitid}<NAME>#{name}<MEMO>#{memo}</STMTTRN>\n" \
      "</BANKTRANLIST></STMTRS></STMTTRNRS></BANKMSGSRSV1></OFX>\n"
  end

  test "a QIF file previews, skips the unreadable record with its reason, and imports the valid one" do
    preview("!Type:Bank\nD11/23/2026\nT-2.34\nPGood Shop\nMmemo\n^\nD99/99/2026\nT-1.00\nPBad\n^\n", "bank.qif")
    assert_response :success
    assert_select "tr[data-status=new]", text: /Good Shop/
    assert_select ".plan-settings__errors, .import-preview__problems", text: /Skipped record 2: the date is missing or not valid/
    assert_no_difference -> { live.count } do
      assert_select "form.import-confirm"
    end
    assert_difference -> { live.count }, 1 do
      confirm
    end
    assert_equal [ -2_340 ], imported.pluck(:amount)
  end

  test "an OFX file imports once and the same file again adds nothing" do
    ofx = "OFXHEADER:100\n<OFX><STMTTRN><TRNTYPE>DEBIT<DTPOSTED>20261123<TRNAMT>-4.56<FITID>S1<NAME>Shop<MEMO>m</STMTTRN></OFX>"
    preview(ofx, "bank.ofx")
    assert_difference -> { live.count }, 1 do
      confirm
    end
    assert_equal [ -4_560 ], imported.pluck(:amount)
    preview(ofx, "bank.ofx")
    assert_select "tr[data-status=skipped]", text: /Already imported/
    assert_select "form.import-confirm", count: 0
    assert_equal [ -4_560 ], imported.pluck(:amount)
  end

  test "a QFX file reads like an OFX file" do
    preview("<OFX><STMTTRN><DTPOSTED>20261123<TRNAMT>-4.56<NAME>Q<MEMO>m</STMTTRN></OFX>", "bank.qfx")
    assert_select "tr[data-status=new]", text: /Q/
  end

  test "a bank file with no readable record says so and offers no import" do
    preview("!Type:Bank\nDnope\nTnope\n^\n", "bad.qif")
    assert_select "form.import-confirm", count: 0
    assert_select "body", text: /Skipped record 1/
  end

  # Finding 1 of the review on PR #326: imported bank-file rows were uncleared.
  test "[reference] a QIF row is saved cleared, unapproved, uncategorized, with its memo, and moves the cleared balance" do
    assert_equal [ 45_000, 45_000, 0 ], balances
    preview(QIF, "bank.qif")
    assert_select "form.import-confirm .import-confirm__note", text: /1 new \(cleared, not approved/
    confirm
    tx = imported.sole
    assert_equal [ "cleared", false, nil, "Synthetic memo", -1_230 ], [ tx.cleared, tx.approved, tx.category_id, tx.memo, tx.amount ]
    assert_equal "Synthetic Payee", tx.payee.name
    assert_equal [ 43_770, 43_770, 0 ], balances
  end

  test "[reference] an OFX row is saved cleared and unapproved: Savings 45.00 to 40.44, uncleared unchanged" do
    preview(ofx(fitid: "SYNTHETIC_UNIQUE"), "bank.ofx")
    confirm
    tx = imported.sole
    assert_equal [ "cleared", false, nil, -4_560 ], [ tx.cleared, tx.approved, tx.category_id, tx.amount ]
    assert_equal [ 40_440, 40_440, 0 ], balances
  end

  test "[reference] a QFX row previews, imports cleared and unapproved, and is not added twice" do
    qfx = ofx(fitid: "SYNTHETIC_QFX", name: "SYNTHETIC QFX SHOP", memo: "QFX memo")
    preview(qfx, "bank.qfx")
    assert_select "tr[data-status=new]", text: /QFX memo/
    confirm
    tx = imported.sole
    assert_equal [ "cleared", false, -4_560, "QFX memo" ], [ tx.cleared, tx.approved, tx.amount, tx.memo ]
    assert_equal [ 40_440, 40_440, 0 ], balances
    preview(qfx, "bank.qfx")
    assert_select "tr[data-status=skipped]", text: /Already imported/
    assert_select "form.import-confirm", count: 0
    assert_equal [ 1, [ 40_440, 40_440, 0 ] ], [ imported.count, balances ]
  end

  test "a CSV import still adds uncleared rows" do
    preview("Date,Payee,Outflow,Inflow\n2026-11-23,Shop,1.00,\n", "bank.csv", date_format: "iso")
    assert_select ".import-confirm__note", text: /1 new \(uncleared, not approved/
    confirm
    assert_equal "uncleared", imported.sole.cleared
  end

  # Finding 2: the column choices were reset for bank files.
  test "[reference] Payee and Memo can be swapped on a QIF file, and the form keeps the choices" do
    preview(QIF, "bank.qif", column_payee: "3", column_memo: "2")
    assert_select "tr[data-status=new] td:nth-child(3)", text: /Synthetic memo/
    assert_select "tr[data-status=new] td:nth-child(5)", text: "SYNTHETIC PAYEE"
    assert_select "#import_column_payee option[selected][value='3']"
    assert_select "#import_column_memo option[selected][value='2']"
    assert_select "#import_date_format option[selected][value='us']"
    confirm
    tx = imported.sole
    assert_equal [ "Synthetic memo", "SYNTHETIC PAYEE" ], [ tx.payee.name, tx.memo ]
  end

  test "[reference] Memo can be left out on a QIF file, and reset brings it back" do
    preview(QIF, "bank.qif", column_memo: "none")
    assert_select "tr[data-status=new] td:nth-child(5)", text: ""
    assert_select "#import_column_memo option[selected][value='none']"
    preview(QIF, "bank.qif", column_memo: "", column_payee: "")
    assert_select "tr[data-status=new] td:nth-child(5)", text: "Synthetic memo"
    confirm
    assert_equal "Synthetic memo", imported.sole.memo
  end

  test "Memo left out on an OFX file imports no memo" do
    preview(ofx(fitid: "M1"), "bank.ofx", column_memo: "none")
    confirm
    assert_nil imported.sole.memo
  end
end
