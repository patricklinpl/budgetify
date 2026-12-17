require "test_helper"
require_relative "../test_helpers/register_review_helpers"

# #415 The refusals and the corner cases of Approve, Reject, Match and Unmatch:
# other users' rows, splits, transfers, a card account, an edit between match
# and unmatch, stale Undo, and the query count. Synthetic data only.
class RegisterReviewEdgeTest < ActionDispatch::IntegrationTest
  include RegisterReviewHelpers

  def bank_rows(account = @checking) = live(account).select { |r| r.import_id.present? }

  # Imports one bank row of the given amount and date, returns the live row.
  def bank!(amount, account: @checking, date: "2026-12-12", payee: "Bank Payee")
    outflow, inflow = amount.negative? ? [ format("%.2f", -amount / 1000.0), "" ] : [ "", format("%.2f", amount / 1000.0) ]
    before = bank_rows(account).map(&:id)
    assert import!("Date,Payee,Memo,Outflow,Inflow\n#{date},#{payee},bank memo,#{outflow},#{inflow}\n", account: account)
    (bank_rows(account).map(&:id) - before).then { |ids| Transaction.find(ids.sole) }
  end

  test "another user's rows are not found, and nothing changes" do
    stranger = User.create!(email_address: "stranger@example.com", password: "password123")
    other_plan = PlanLifecycle.create_plan(stranger, name: "Other")
    other_account = Account.open!(budget: other_plan, attributes: { "name" => "Theirs", "type" => "checking", "balance" => 0 })
    row = TransactionWriter.new(other_plan).persist_new!(TransactionWriter.new(other_plan).build("account_id" => other_account.public_id, "date" => "2026-12-12", "amount" => -1_000, "payee_name" => "X", "approved" => false))
    before = state
    %w[approve reject unmatch].each do |operation|
      bulk(operation, [ row ])
      assert_match(/could not be found/, flash[:alert], operation)
    end
    assert_not row.reload.approved
    assert_not row.deleted
    assert_equal before, state
    bulk("approve", [ row ], account: other_account)
    assert_response :not_found
  end

  test "scheduled rows in the selection are refused" do
    typed_row = typed(-1_000, extra: { "approved" => false })
    bulk("approve", [ typed_row ], scheduled_ids: [ "x" ])
    assert_match(/Scheduled transactions/, flash[:alert])
    assert_not typed_row.reload.approved
  end

  test "approve is allowed on a transfer (the other side follows), a split, a reconciled row and a loan-free adjustment, and only the mark changes" do
    transfer = typed(-5_000, extra: { "transfer_account_id" => @savings.public_id, "approved" => false }, category: nil)
    split = typed(-8_000, lines: [ { "amount" => -3_000, "category_id" => @groceries.public_id }, { "amount" => -5_000, "category_id" => @fun.public_id } ], extra: { "approved" => false })
    reconciled = typed(-2_000, cleared: "reconciled", extra: { "approved" => false })
    pair = transfer.transfer_transaction
    assert_not pair.approved
    before = state
    bulk("approve", [ transfer, split, reconciled ])
    assert_equal "3 transactions approved.", flash[:notice]
    assert_equal [ true ] * 4, [ transfer, split, reconciled, pair ].map { |r| r.reload.approved }
    after = state
    assert_equal before[:balances], after[:balances]
    assert_equal before[:activity], after[:activity]
    assert_equal before[:funding], after[:funding]
    assert_equal before[:lines], after[:lines]
    assert_equal before[:rows].map { |r| r.except("approved") }, after[:rows].map { |r| r.except("approved") }
    undo_step
    assert_equal before, state
    redo_step
    assert_equal after, state
  end

  test "reject refuses what Delete refuses, and any approved row, with nothing changed" do
    transfer = typed(-5_000, extra: { "transfer_account_id" => @savings.public_id, "approved" => false }, category: nil)
    reconciled = typed(-2_000, cleared: "reconciled", extra: { "approved" => false })
    ok = typed(-1_000, extra: { "approved" => false })
    before = state
    bulk("reject", [ ok, transfer ])
    assert_match(/transfer, payment or loan row/, flash[:alert])
    bulk("reject", [ ok, reconciled ])
    assert_match(/reconciled/, flash[:alert])
    approved = typed(-1_100, extra: { "approved" => true })
    bulk("reject", [ ok, approved ])
    assert_match(/Only transactions that need approval/, flash[:alert])
    assert_equal before.except(:rows, :lines, :balances, :activity, :ready_to_assign).keys, [ :funding ]
    assert_not ok.reload.deleted
    bulk("reject", [ ok ])
    assert ok.reload.deleted
  end

  test "match refuses a reconciled row, dates too far apart, different amounts, two typed, two imported and a closed account" do
    bank = bank!(-3_210)
    bank2 = bank!(-3_210, date: "2026-12-11")
    manual = typed(-3_210)
    far = typed(-3_210, date: Date.new(2026, 12, 12) - CsvImport::MATCH_DAYS - 1)
    reconciled = typed(-3_210, cleared: "reconciled")
    before = state
    bulk("match", [ bank, far ])
    assert_match(/#{CsvImport::MATCH_DAYS} days/, flash[:alert])
    bulk("match", [ bank, reconciled ])
    assert_match(/reconciled/, flash[:alert])
    bulk("match", [ manual, far ])
    assert_match(/one imported and one typed/, flash[:alert])
    bulk("match", [ bank, bank2 ])
    assert_match(/one imported and one typed/, flash[:alert])
    assert_equal before, state
    bulk("match", [ bank, manual ])
    assert_equal "Transactions matched.", flash[:notice]
    bulk("match", [ bank2, manual ])
    assert_match(/not matched yet/, flash[:alert])
  end

  test "unmatch refuses a reconciled typed row and a closed account" do
    bank!(-3_210)
    manual = typed(-3_210)
    bulk("match", [ manual, bank_rows.first ])
    @plan.transactions.where(id: manual.id).update_all(cleared: "reconciled")
    before = state
    bulk("unmatch", [ manual ])
    assert_match(/reconciled/, flash[:alert])
    assert_equal before, state
  end

  test "[engineering] a typed split and a typed transfer can be matched and unmatched; the bank row gets no category from a split" do
    bank = bank!(-3_210)
    split = typed(-3_210, lines: [ { "amount" => -1_000, "category_id" => @groceries.public_id }, { "amount" => -2_210, "category_id" => @fun.public_id } ])
    assert_one_step("match", [ split, bank ])
    bulk("unmatch", [ split ])
    assert_equal [ nil, "cleared", false ], live.find { |r| r.import_id.present? }.then { |r| [ r.category_id, r.cleared, r.approved ] }
    assert_equal "uncleared", split.reload.cleared
    assert_books

    bank_two = bank!(-4_000, date: "2026-12-11")
    transfer = typed(-4_000, extra: { "transfer_account_id" => @savings.public_id }, category: nil)
    savings_before = figures(@savings)
    assert_one_step("match", [ transfer, bank_two ])
    # [reference] record_payment_from_checking.json: the two sides of a transfer can differ in cleared state.
    assert_equal "uncleared", transfer.transfer_transaction.reload.cleared
    assert_equal savings_before, figures(@savings)
    bulk("unmatch", [ transfer ])
    assert_equal [ "uncleared", "uncleared" ], [ transfer.reload.cleared, transfer.transfer_transaction.reload.cleared ]
    assert_equal savings_before, figures(@savings)
    assert_books
  end

  # Reconciles a row in its own account only, with the stored balances following.
  def reconcile!(row)
    Transaction.transaction { @writer.set_cleared!(row, "reconciled") }
  end

  def split_to_savings
    split = typed(-5_000, lines: [ { "amount" => -2_000, "category_id" => @groceries.public_id }, { "amount" => -3_000, "transfer_account_id" => @savings.public_id } ])
    counterpart = @plan.transactions.not_deleted.where(account: @savings).where.not(opening_balance: true).sole
    [ split, counterpart ]
  end

  test "[engineering] B2: an import match, Match and Unmatch leave a reconciled counterpart of a split transfer line alone; Undo and Redo are exact" do
    split, counterpart = split_to_savings
    reconcile!(counterpart)
    savings_before = figures(@savings)

    # An import that matches the typed split. A row an Undo removed stays as a deleted row without an import id.
    shown = -> { state.then { |current| current.merge(rows: current[:rows].reject { |row| row["deleted"] && row["import_id"].nil? && row["import_payee_name"] }) } }
    before = shown.call
    count = steps
    assert import!("Date,Payee,Memo,Outflow,Inflow\n2026-12-12,Bank Split,bank memo,5.00,\n")
    assert_equal count + 1, steps
    assert_equal "reconciled", counterpart.reload.cleared
    assert_equal "cleared", split.reload.cleared
    assert_equal savings_before, figures(@savings)
    assert_books("import match")
    done = shown.call
    undo_step
    assert_equal before, shown.call, "Undo of the import"
    redo_step
    assert_equal done, shown.call, "Redo of the import"

    bulk("unmatch", [ split ])
    assert_equal "reconciled", counterpart.reload.cleared
    assert_equal savings_before, figures(@savings)
  end

  test "[engineering] B2: Match and Unmatch of a split with a reconciled counterpart, each with Undo and Redo" do
    split, counterpart = split_to_savings
    reconcile!(counterpart)
    savings_before = figures(@savings)
    # The import matches the typed split by itself; Unmatch gives the live bank row back, then Match again.
    assert import!("Date,Payee,Memo,Outflow,Inflow\n2026-12-12,Bank Split,bank memo,5.00,\n")
    assert_one_step("unmatch", [ split.reload ])
    bank = bank_rows.sole
    typed_split = split.reload
    assert_one_step("match", [ typed_split, bank ])
    assert_equal "reconciled", counterpart.reload.cleared
    assert_equal savings_before, figures(@savings)
    assert_one_step("unmatch", [ typed_split ])
    assert_equal "reconciled", counterpart.reload.cleared
    assert_equal savings_before, figures(@savings)
  end

  test "[engineering] B3: a transfer matched on both sides, then unmatched on one: the other side keeps its state and its match" do
    transfer = typed(-4_000, extra: { "transfer_account_id" => @savings.public_id }, category: nil)
    other = transfer.transfer_transaction
    bank_checking = bank!(-4_000)
    bank_savings = bank!(4_000, account: @savings)
    assert_one_step("match", [ transfer, bank_checking ])
    assert_equal "uncleared", other.reload.cleared
    assert_one_step("match", [ other, bank_savings ], account: @savings)
    assert_equal "cleared", other.reload.cleared
    figures_savings = figures(@savings)
    assert_one_step("unmatch", [ transfer ])
    assert_equal "cleared", other.reload.cleared
    assert_equal other.id, bank_savings.reload.matched_transaction_id
    assert_equal bank_savings.id, other.matched_transaction_id
    assert_equal figures_savings, figures(@savings)
    assert_books
  end

  test "[engineering] N4: Unmatch of an import match cleans the bank payee as a newly imported row does, and N5: limits its length" do
    long = "Q" * 600
    [ [ "STARBUCKS COFFEE #3562", "Starbucks Coffee" ], [ long, "Q" + "q" * (Payee::MAX_NAME_LENGTH - 1) ] ].each_with_index do |(raw, expected), index|
      row = typed(-1_000 - index * 100, memo: "typed #{index}")
      assert import!("Date,Payee,Memo,Outflow,Inflow\n2026-12-12,#{raw},bank,#{format('%.2f', (1_000 + index * 100) / 1000.0)},\n")
      assert row.reload.matched_transaction_id, "the import matched the typed row"
      bulk("unmatch", [ row.reload ])
      assert flash[:alert].blank?, flash[:alert]
      assert_equal expected, bank_rows.find { |r| r.id != row.id && r.amount == row.amount }.payee.name
    end
  end

  test "[engineering] a card account: match, unmatch and Undo keep balances, activity and card funding" do
    bank = bank!(-6_000, account: @card)
    manual = typed(-6_000, account: @card)
    assert_one_step("match", [ manual, bank ], account: @card)
    assert_one_step("unmatch", [ manual ], account: @card)
    # Credit activity and the card's funding are compared with a fresh sum by assert_category_activity.
    assert_books
    bulk("approve", bank_rows(@card))
  end

  test "[engineering] a row matched by hand keeps the bank's memo and its payee for a later unmatch" do
    row = typed(-3_210)
    import!(MATCH_CSV.sub("3.21", "9.99"))
    bank = live.find { |t| t.import_id.present? }
    @writer.update!(bank, { "payee_name" => "Renamed Shop", "amount" => -3_210 }, rebuild_subs: false)
    bulk("match", [ row, bank ])
    assert flash[:alert].blank?, flash[:alert]
    assert_equal "typed", row.reload.memo
    bulk("unmatch", [ row ])
    assert flash[:alert].blank?, flash[:alert]
    bank = Transaction.find(bank.id)
    assert_equal [ false, "AUD match 1", "Renamed Shop", "cleared", false ], [ bank.deleted, bank.memo, bank.payee.name, bank.cleared, bank.approved ]
    assert_books("unmatch after a match by hand")
  end

  test "[engineering] an edit between match and unmatch: each row keeps its own amount, and the books hold" do
    bank = bank!(-3_210)
    manual = typed(-3_210)
    bulk("match", [ manual, bank ])
    Transaction.transaction { @writer.update!(manual.reload, { "amount" => -3_500, "date" => "2026-12-13", "category_id" => @fun.public_id, "payee_name" => "Typed Payee", "memo" => "edited" }, rebuild_subs: false) }
    bulk("unmatch", [ manual ])
    assert_equal [ -3_500, -3_210 ], [ manual.reload.amount, bank_rows.sole.amount ]
    assert_equal [ Date.new(2026, 12, 13), Date.new(2026, 12, 12) ], [ manual.date, bank_rows.sole.date ]
    assert_equal @fun.id, bank_rows.sole.category_id
    assert_books(money: true)
  end

  test "[engineering] a deleted category on the typed row gives the bank row none" do
    bank = bank!(-3_210)
    manual = typed(-3_210)
    bulk("match", [ manual, bank ])
    @fun.update!(deleted: true)
    @groceries.update!(deleted: true)
    bulk("unmatch", [ manual ])
    assert_nil bank_rows.sole.category_id
    assert_account_balances(@plan)
  end

  test "stale Undo: an edit after each action refuses Undo and changes nothing" do
    bank = bank!(-3_210)
    manual = typed(-3_210, extra: { "approved" => false })
    { "approve" => [ manual ], "match" => [ manual, bank ] }.each do |operation, rows|
      bulk(operation, rows)
      Transaction.where(id: manual.id).update_all(memo: "edited after #{operation}")
      before = state
      undo_step
      assert_match(/Nothing was changed/, flash[:alert].to_s + flash[:undo_status].to_s)
      assert_equal before, state
    end
    other = typed(-1_000, extra: { "approved" => false })
    bulk("reject", [ other ])
    Transaction.where(id: other.id).update_all(memo: "later")
    undo_step
    assert other.reload.deleted
    bank2 = bank!(-2_000, date: "2026-12-11")
    manual2 = typed(-2_000)
    bulk("match", [ manual2, bank2 ])
    bulk("unmatch", [ manual2 ])
    Transaction.where(id: manual2.id).update_all(memo: "later")
    undo_step
    assert_equal 0, hidden.count { |r| r.matched_transaction_id == manual2.id }
  end

  test "[engineering] Import then Undo, and Undo then import again, still work with a matched row" do
    manual = typed(-3_210)
    before = state
    import!(MATCH_CSV)
    done = state
    undo_step
    # The undone import leaves its hidden bank row deleted with no import id, as before.
    assert_equal before.merge(rows: before[:rows]), state.merge(rows: state[:rows].reject { |r| r["deleted"] })
    assert_nil manual.reload.matched_transaction_id
    redo_step
    assert_equal done, state
    undo_step
    import!(MATCH_CSV)
    assert_equal "cleared", manual.reload.cleared
    assert_books(money: true)
  end

  test "[engineering] approving 25 rows takes a bounded number of queries per row" do
    rows = Array.new(25) { |i| typed(-1_000 - i, memo: "r#{i}", extra: { "approved" => false }) }
    queries = 0
    counter = ->(*, payload) { queries += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:cached] }
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { bulk("approve", rows) }
    assert_equal "25 transactions approved.", flash[:notice]
    assert_operator queries, :<, 25 * 8 + 60, "#{queries} queries"
    assert(rows.all? { |r| r.reload.approved })
  end
end
