require "test_helper"
require_relative "../test_helpers/register_review_helpers"

# #415 Approve, Reject, Match and Unmatch on imported rows, and imported rows
# that are cleared. Synthetic data only. Every balance is read again from the
# database. [reference] fixtures/undocumented/register/file_import/*.json and
# import_review/*.json.
class RegisterReviewTest < ActionDispatch::IntegrationTest
  include RegisterReviewHelpers

  test "[reference] csv_import.json: a CSV adds three cleared rows that need approval; the same file again adds nothing" do
    assert_equal [ 1_000_000, 0, 1_000_000 ], figures
    assert import!(CSV3)
    rows = live.reject(&:opening_balance?)
    assert_equal [ -12_500, -4_250, 7_000 ], rows.map(&:amount)
    assert_equal [ [ "cleared", false ] ] * 3, rows.map { |r| [ r.cleared, r.approved ] }
    assert_equal [ 990_250, -9_750, 1_000_000 ], figures
    assert_not import!(CSV3), "csv_reimport_duplicates.json: nothing to import"
    assert_equal [ 990_250, -9_750, 1_000_000 ], figures
    assert_equal 3, live.count { |r| r.import_id.present? }
  end

  test "[reference] manual_then_import_match.json: a typed row that gets matched becomes cleared, one row, working falls by 3.21 once" do
    typed(-3_210, memo: "AUD match manual")
    assert_equal [ 996_790, 0, 996_790 ], figures
    assert import!(MATCH_CSV)
    row = live.find { |r| r.amount == -3_210 }
    assert_equal [ "AUD match manual", @groceries.id, "cleared", true ], [ row.memo, row.category_id, row.cleared, row.approved ]
    assert_equal "Typed Payee", row.payee.name
    assert_equal [ 996_790, -3_210, 1_000_000 ], figures
    assert_equal 1, hidden.size
    assert_equal [ row.id, row.matched_transaction_id ], [ hidden.first.matched_transaction_id, hidden.first.id ]
    assert_not import!(MATCH_CSV)
    assert_books(money: true)
  end

  test "[reference] unmatch.json then match_again.json: two rows, then one again, with the same balances" do
    manual = typed(-3_210, memo: "AUD match manual")
    import!(MATCH_CSV)
    bulk("unmatch", [ manual ])
    assert_equal "Transaction unmatched.", flash[:notice]
    typed_row = manual.reload
    bank = live.find { |r| r.import_id.present? }
    assert_equal [ "uncleared", true, "AUD match manual", @groceries.id, nil ], [ typed_row.cleared, typed_row.approved, typed_row.memo, typed_row.category_id, typed_row.matched_transaction_id ]
    assert_equal [ "cleared", false, "AUD match 1", @groceries.id, -3_210, Date.new(2026, 12, 12), "AUD match", nil ], [ bank.cleared, bank.approved, bank.memo, bank.category_id, bank.amount, bank.date, bank.payee.name, bank.matched_transaction_id ]
    assert_equal 0, hidden.size
    assert_equal 2, live.count { |r| !r.opening_balance? }
    # Cleared stays -3.21, uncleared 1,000.00 - 3.21 more, working 993.58 (two rows of 3.21).
    assert_equal [ 993_580, -3_210, 996_790 ], figures
    assert_not import!(MATCH_CSV), "the file again adds nothing and does not match the two again"
    assert_equal 2, live.count { |r| !r.opening_balance? }

    bulk("match", [ typed_row, bank ])
    assert_equal "Transactions matched.", flash[:notice]
    assert_equal [ 996_790, -3_210, 1_000_000 ], figures
    row = live.find { |r| r.amount == -3_210 }
    assert_equal [ "AUD match manual", "cleared", true ], [ row.memo, row.cleared, row.approved ]
    assert_equal 1, hidden.size
    assert_equal "AUD match 1", hidden.first.memo, "the hidden row keeps its memo, the shown row does not take it"
    assert_books(money: true)
  end

  test "[reference] approve_one.json and approve_all.json: only the approval mark goes" do
    import!(CSV3)
    rows = live.reject(&:opening_balance?)
    before = state
    knowledge = rows.map { |r| r.reload.knowledge }
    bulk("approve", [ rows.first ])
    assert_equal "1 transaction approved.", flash[:notice]
    assert_equal [ true, false, false ], rows.map { |r| r.reload.approved }
    after_one = state
    assert_equal before[:balances], after_one[:balances]
    assert_equal before[:activity], after_one[:activity]
    assert_equal before[:ready_to_assign], after_one[:ready_to_assign]
    assert_equal before[:rows].map { |r| r.except("approved") }, after_one[:rows].map { |r| r.except("approved") }
    assert_operator rows.first.knowledge, :>, knowledge.first
    assert_equal knowledge[1..], rows[1..].map(&:knowledge), "an unchanged row keeps its knowledge"
    bulk("approve", rows)
    assert_equal "2 transactions approved. 1 already approved.", flash[:notice]
    assert_equal [ true ] * 3, rows.map { |r| r.reload.approved }
    assert_equal before[:balances], state[:balances]
    count = steps
    bulk("approve", rows)
    assert_equal "The selected transactions are already approved.", flash[:notice]
    assert_equal count, steps, "no step is recorded when every row was approved"
  end

  # reject_one.json did not try a re-import. A reject is a delete (is_tombstone), and
  # [reference: payees/renaming_rule/import_applies_rule.json] shows a CSV row deleted
  # after import being added again by the same file, so a rejected CSV row comes back once.
  test "[reference] reject_one.json: the row is removed at once; the same CSV file adds it back once" do
    import!(CSV3)
    imported = figures
    row = live.find { |r| r.amount == -12_500 }
    bulk("reject", [ row ])
    assert_equal "1 transaction rejected.", flash[:notice]
    assert row.reload.deleted
    assert_equal "CSV:-12500:2026-12-10:1", row.import_id
    assert_equal [ 1_002_750, 2_750, 1_000_000 ], figures
    assert import!(CSV3)
    assert row.reload.deleted, "the rejected row stays rejected"
    back = live.select { |r| r.amount == -12_500 }
    assert_equal [ "CSV:-12500:2026-12-10:1" ], back.map(&:import_id)
    assert_not_equal row.id, back.first.id
    assert_equal 3, live.count { |r| r.import_id.present? }
    assert_equal imported, figures
    assert_not import!(CSV3), "csv_reimport_duplicates.json: nothing to import"
    assert_equal 3, live.count { |r| r.import_id.present? }
    assert_books
  end

  test "[reference] all four table rows in one sequence, then Undo and Redo each" do
    manual = typed(-3_210, memo: "AUD match manual")
    import!(MATCH_CSV)
    assert_one_step("unmatch", [ manual ])
    bank = live.find { |r| r.import_id.present? }
    assert_one_step("match", [ manual.reload, bank ])
    bulk("unmatch", [ manual ])
    assert_one_step("approve", [ live.find { |r| r.import_id.present? } ])
    import!(CSV3)
    fresh = live.find { |r| r.amount == -12_500 }
    assert_one_step("reject", [ fresh ])
  end

  test "refusals: approved rows cannot be rejected, and a wrong selection for match or unmatch changes nothing" do
    manual = typed(-3_210)
    other = typed(-5_000, memo: "second")
    import!(MATCH_CSV)
    import!(CSV3)
    before = state
    bank = live.find { |r| r.amount == -12_500 }
    bulk("reject", [ manual ])
    assert_match(/already approved/, flash[:alert])
    bulk("match", [ manual, other ])
    assert_match(/one imported and one typed/, flash[:alert])
    bulk("match", [ manual ])
    assert_match(/exactly two/, flash[:alert])
    bulk("unmatch", [ bank ])
    assert_match(/must be matched/, flash[:alert])
    bulk("unmatch", [ other ])
    assert_match(/must be matched/, flash[:alert])
    bulk("match", [ other, bank ])
    assert_match(/same amount/, flash[:alert])
    assert_equal before[:rows], state[:rows]
    assert_equal before[:balances], state[:balances]
  end
end
