# Matching a bank row to a row typed by hand, and undoing it (#415).
#
# [reference] fixtures/undocumented/register/import_review/*.json and
# file_import/*.json:
# - Match leaves ONE row: the typed row keeps its payee, memo and category,
#   becomes cleared and approved; the bank row's memo is not shown.
# - Unmatch gives two rows: the typed one (not cleared, approved) and the bank's
#   (its own memo, cleared, needs approval, the typed row's category).
# [engineering] A match keeps the bank row as a hidden counterpart: a deleted
# transaction with the import id, linked to the typed row both ways through
# matched_transaction_id, so a second import of the file adds nothing. The
# money of the hidden row is never counted. All writes run inside the caller's
# database transaction, usually inside TransactionWriter#group! (one Undo step).
class TransactionMatch
  class Refused < TransactionWriter::Invalid; end

  # Rows of this budget the caller already read fresh and locked.
  def initialize(budget, writer)
    @budget = budget
    @writer = writer
  end

  # The one definition of a stored match, shared by the file import and by
  # Match. `bank` is a saved row whose money is not counted (the caller took its
  # effects back, or created it hidden). The typed row becomes cleared, approved
  # and linked, through the writer so account balances follow. The hidden row
  # keeps its own date, payee and memo, for Unmatch.
  def store!(typed, bank)
    bank.update!(deleted: true, approved: true, cleared: "uncleared", category: nil, matched_transaction: typed)
    @writer.set_cleared!(typed, "cleared", approved: true)
    typed.reload.update!(matched_transaction: bank)
  end

  # Match two selected rows: one imported (an import id) and one typed. Raises
  # Refused with the reason, before anything is written.
  def match!(rows)
    typed, imported = check_match(rows)
    @writer.apply_all_amounts!(imported, -1)
    store!(typed, imported)
  end

  # The reason these rows cannot be matched, as a Refused.
  def check_match(rows)
    raise Refused, "Select exactly two transactions to match." unless rows.size == 2

    imported_rows, typed_rows = rows.partition { |row| row.import_id.present? }
    raise Refused, "Select one imported and one typed transaction to match." unless imported_rows.one? && typed_rows.one?

    imported = imported_rows.first
    typed = typed_rows.first
    raise Refused, "That account is closed." if imported.account.closed
    raise Refused, "Matching needs transactions that are not matched yet." if rows.any? { |row| row.matched_transaction_id.present? }
    raise Refused, "A reconciled transaction cannot be matched." if rows.any? { |row| row.cleared == "reconciled" }
    raise Refused, "The two transactions must have the same amount." unless imported.amount == typed.amount
    raise Refused, "The two transactions must be at most #{CsvImport::MATCH_DAYS} days apart." if (imported.date - typed.date).abs > CsvImport::MATCH_DAYS
    raise Refused, "An imported split or transfer cannot be matched." if plain_problem?(imported) || imported.transfer_account_id.present? || imported.transfer_transaction_id.present? || split?(imported)
    raise Refused, "That transaction cannot be matched." if plain_problem?(typed) || @writer.split_transfer_source(typed)

    pair = typed.transfer_transaction
    raise Refused, "A reconciled transaction cannot be matched." if pair && !pair.deleted && pair.cleared == "reconciled"
    [ typed, imported ]
  end

  # The reason one selected row cannot be unmatched, or nil.
  def unmatch_problem(typed)
    bank = typed.matched_transaction
    return "That transaction is not matched." if bank.nil? || !bank.deleted || bank.import_id.blank? || bank.matched_transaction_id != typed.id
    return "A reconciled transaction cannot be unmatched." if typed.cleared == "reconciled"
    return "That account is closed." if typed.account.closed

    pair = typed.transfer_transaction
    "A reconciled transaction cannot be unmatched." if pair && !pair.deleted && pair.cleared == "reconciled"
  end

  # Unmatch the typed rows (each linked to its hidden bank row): the typed row
  # keeps everything and becomes uncleared and approved; the hidden row becomes
  # a live row with its own date, amount, payee and memo, cleared, needing
  # approval, with the typed row's category when it has one the account offers.
  def unmatch!(typed_rows)
    typed_rows.each do |typed|
      problem = unmatch_problem(typed)
      raise Refused, problem if problem
    end
    typed_rows.each do |typed|
      bank = typed.matched_transaction
      category = offered_category(typed)
      @writer.set_cleared!(typed, "uncleared")
      typed.reload.update!(matched_transaction: nil)
      bank.update!(deleted: false, cleared: "cleared", approved: false, category: category, payee: bank_payee(bank), matched_transaction: nil)
      @writer.apply_all_amounts!(bank, +1)
    end
  end

  private
    def plain_problem?(row)
      row.opening_balance? || row.loan_kind.present? || row.balance_adjustment? || loan_side?(row)
    end

    def loan_side?(row)
      row.account.loan? || row.transfer_account&.loan?
    end

    def split?(row)
      row.sub_transactions.any? { |sub| !sub.deleted? }
    end

    # The payee the hidden row had when it was matched by hand; an import match
    # stores only the bank's text.
    def bank_payee(bank)
      return bank.payee if bank.payee && !bank.payee.deleted

      @writer.payee_for(bank.import_payee_name.presence || bank.import_payee_name_original)
    end

    # The typed row's category when the row is not a split and the account
    # offers the category [engineering].
    def offered_category(typed)
      category = typed.category
      return nil if category.nil? || split?(typed) || category.deleted || !typed.account.on_budget? || typed.account.loan?
      return nil if category.payment_account_id.present?

      category.internal? ? (category if typed.account.inflow_category_option == category) : category
    end
end
