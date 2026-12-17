require "test_helper"

# QIF, OFX and QFX files through the same preview and confirm steps as a CSV.
# [reference] Issue #62 IMPORT-QIF-01, IMPORT-OFX-01 and IMPORT-QFX-01: one simple
# record previews and imports as one cleared, unapproved, uncategorized row; Payee and
# Memo can be swapped and Memo left out; reimporting an OFX/QFX row with a FITID
# imported before reports Matched and adds no row. Savings starts at $45.00 as in the
# issue. [engineering] The wording and the skipped-record list are this app's own.
# Synthetic data.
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
    assert_select "tr[data-status=matched]", text: /Matched \(already imported\).*same FITID \(S1\): 2026-11-23, Shop, -\$4\.56/m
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
    assert_equal [ "cleared", false, nil, -4_560, "FITID:SYNTHETIC_UNIQUE" ], [ tx.cleared, tx.approved, tx.category_id, tx.amount, tx.import_id ]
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
    assert_select "tr[data-status=matched]", text: /already imported.*same FITID \(SYNTHETIC_QFX\)/m
    assert_select "form.import-confirm", count: 0
    assert_equal [ 1, [ 40_440, 40_440, 0 ] ], [ imported.count, balances ]
  end

  test "[reference] a CSV import adds cleared rows too (#415, csv_import.json)" do
    preview("Date,Payee,Outflow,Inflow\n2026-11-23,Shop,1.00,\n", "bank.csv", date_format: "iso")
    assert_select ".import-confirm__note", text: /1 new \(cleared, not approved/
    confirm
    assert_equal "cleared", imported.sole.cleared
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

  # Finding 3: the repeat check went by date and amount, not FITID.
  test "[reference] OFX rows on the same day for the same amount with different FITIDs are both imported" do
    preview(ofx(fitid: "A1"), "first.ofx")
    confirm
    preview(ofx(fitid: "A2"), "second.ofx")
    assert_select "tr[data-status=new]", count: 1
    assert_difference -> { imported.count }, 1 do
      confirm
    end
    assert_equal [ 35_880, 35_880, 0 ], balances
  end

  test "[reference] reimporting an identical FITID reports Matched with one row and no duplicate debit" do
    preview(ofx(fitid: "SYNTHETIC_UNIQUE"), "bank.ofx")
    confirm
    assert_equal [ 1, [ 40_440, 40_440, 0 ] ], [ imported.count, balances ]
    preview(ofx(fitid: "SYNTHETIC_UNIQUE"), "bank.ofx")
    assert_select "tr[data-status=matched]", count: 1
    assert_select "tr[data-status=new]", count: 0
    assert_select ".import-preview__counts", text: /0 new, 0 matched to a transaction you entered, 1 matched to a transaction already imported, 0 skipped/
    assert_select "form.import-confirm", count: 0
    assert_equal [ 1, [ 40_440, 40_440, 0 ] ], [ imported.count, balances ]
  end

  test "[engineering] an OFX row with a FITID imported before is matched even when the bank changed its date or amount" do
    preview(ofx(fitid: "B1"), "first.ofx")
    confirm
    preview(ofx(fitid: "B1", date: "20261124", amount: "-4.65") + ofx(fitid: "B2", amount: "-1.00"), "again.ofx")
    assert_select "tr[data-status=matched]", text: /same FITID \(B1\)/
    assert_select "tr[data-status=new]", count: 1
    assert_select ".import-confirm__note", text: /Rows matched to a transaction already imported add nothing/
    assert_select "form.import-confirm button", text: "Import 1 transactions"
    confirm
    assert_equal [ -4_560, -1_000 ].sort, imported.pluck(:amount).sort
  end

  test "[engineering] an OFX row whose import was matched by hand to a typed transfer is not called deleted" do
    other = Account.open!(budget: @budget, attributes: { "name" => "Other", "type" => "checking", "balance" => 0 })
    preview(ofx(fitid: "N6"), "first.ofx")
    confirm
    bank = imported.sole
    writer = TransactionWriter.new(@budget)
    transfer = writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => "2026-11-23", "amount" => -4_560, "transfer_account_id" => other.public_id, "cleared" => "uncleared"))
    post bulk_users_budget_account_transactions_path(@budget.public_id, @account.public_id), params: { operation: "match", transaction_ids: [ transfer.public_id, bank.public_id ] }
    assert_nil flash[:alert]
    assert_equal bank.id, transfer.reload.matched_transaction_id
    preview(ofx(fitid: "N6"), "again.ofx")
    assert_select "tr[data-status=matched]", text: /Matches the transaction already imported with the same FITID \(N6\)/
    assert_select "tr", text: /and then deleted/, count: 0
  end

  test "[engineering] an OFX row whose earlier import the user deleted is skipped" do
    preview(ofx(fitid: "E1"), "first.ofx")
    confirm
    imported.sole.update!(deleted: true)
    preview(ofx(fitid: "E1"), "first.ofx")
    assert_select "tr[data-status=skipped]", text: /Already imported and then deleted: same FITID \(E1\)/
    assert_select "form.import-confirm", count: 0
  end

  test "[engineering] an OFX row whose earlier import was matched to an entered transaction names that transaction" do
    entered = @budget.transactions.create!(account: @account, date: Date.new(2026, 11, 22), amount: -4_560, cleared: "uncleared",
      payee: @budget.payees.create!(name: "Entered Shop"))
    preview(ofx(fitid: "F1"), "first.ofx")
    assert_select "tr[data-status=matched]", text: /Matches a transaction you entered/
    confirm
    preview(ofx(fitid: "F1"), "first.ofx")
    assert_select "tr[data-status=matched]", text: /already imported.*2026-11-22, Entered Shop/m
    assert_select "form.import-confirm", count: 0
    assert_equal [ entered.id ], live.where(amount: -4_560).pluck(:id)
  end

  test "[engineering] a FITID repeated inside one OFX file is imported once" do
    two = ofx(fitid: "C1").sub("</STMTTRN>", "</STMTTRN><STMTTRN><DTPOSTED>20261125<TRNAMT>-9.99<FITID>C1<NAME>Other</STMTTRN>")
    preview(two, "dup.ofx")
    assert_select "tr[data-status=new]", count: 1
    assert_select "tr[data-status=skipped]", text: /Repeats an earlier row of this file: same FITID \(C1\)/
    confirm
    assert_equal [ -4_560 ], imported.pluck(:amount)
  end

  test "[engineering] after Undo of an OFX import the same FITID can be imported again" do
    preview(ofx(fitid: "D1"), "bank.ofx")
    confirm
    assert_equal 1, imported.count
    post users_budget_undo_path(@budget.public_id), headers: TURBO
    assert_equal [ 0, [ 45_000, 45_000, 0 ] ], [ imported.count, balances ]
    preview(ofx(fitid: "D1"), "bank.ofx")
    assert_select "tr[data-status=new]", count: 1
  end
end
