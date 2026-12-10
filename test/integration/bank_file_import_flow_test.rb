require "test_helper"

# QIF, OFX and QFX files through the same preview and confirm steps as a CSV.
# [reference] Issue #62 IMPORT-QIF-01 and IMPORT-OFX-01: one simple record previews,
# imports as one uncleared-or-cleared row (see CsvImportCommit) and a repeat of the
# same row is not added twice. [engineering] The wording and the skipped-record list
# are this app's own. Synthetic data.
class BankFileImportFlowTest < ActionDispatch::IntegrationTest
  TURBO = { "X-Turbo-Request-Id" => "t" }.freeze

  setup do
    @user = User.create!(email_address: "bankfile@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Bank file plan")
    @account = Account.open!(budget: @budget, attributes: { "name" => "Savings", "type" => "savings", "balance" => 0 })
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
    assert_equal [ -2_340 ], live.where.not(amount: 0).pluck(:amount)
  end

  test "an OFX file imports once and the same file again adds nothing" do
    ofx = "OFXHEADER:100\n<OFX><STMTTRN><TRNTYPE>DEBIT<DTPOSTED>20261123<TRNAMT>-4.56<FITID>S1<NAME>Shop<MEMO>m</STMTTRN></OFX>"
    preview(ofx, "bank.ofx")
    assert_difference -> { live.count }, 1 do
      confirm
    end
    assert_equal [ -4_560 ], live.where.not(amount: 0).pluck(:amount)
    preview(ofx, "bank.ofx")
    assert_select "tr[data-status=skipped]", text: /Already imported/
    assert_no_difference -> { live.count } do
      assert_select "form.import-confirm", count: 0
    end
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
end
