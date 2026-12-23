# Writes a previewed CSV import. It reads the stored file again and plans it
# against the data as it is now, and refuses when that plan is not the one the
# user confirmed (the digest). Everything is written in one database
# transaction and recorded as one Undo step; any failure writes nothing.
#
# [reference] YNAB's File-Based Import and Approving and Matching help pages:
# - A matched pair keeps the date, payee, memo and category the user entered
#   and is approved automatically. The amounts are equal by the matching rule.
# - Categories and splits are not imported.
# [engineering] My choices, not observed or documented:
# - [reference] A new row from a CSV is cleared and unapproved (fixtures/undocumented/
#   register/file_import/csv_import.json), like one from a QIF, OFX or QFX file (issue
#   #62 IMPORT-QIF-01, IMPORT-OFX-01, IMPORT-QFX-01) (#415). [reference] YNAB's File-Based Import help
#   says imports clean up payees and auto-categorize by the payee's usual category;
#   the owner asked for that (CsvImport#enrich). A new row gets the cleaned payee and,
#   when the payee has a usual category, that category. Otherwise an inflow on an
#   account that offers "Inflow: Ready to Assign" gets that category, and any other
#   row gets none.
# - A match keeps the bank row as a hidden counterpart: a deleted transaction
#   that carries the import id and the link, so balances are unchanged and a
#   second import of the file skips the row. The manual transaction links to it
#   through matched_transaction_id and BECOMES CLEARED and approved [reference,
#   import_review/manual_then_import_match.json]; the shared TransactionMatch#store!
#   writes it, through TransactionWriter so the stored balances follow (#415).
# - Undo of the import also clears the import id on the rows it removes, so
#   importing the same file again after an Undo brings them back.
# - One Undo step has a larger size cap than an ordinary edit.
class CsvImportCommit
  class Refused < StandardError; end

  STEP_MAX_BYTES = 8 * 1024 * 1024
  Outcome = Struct.new(:created, :matched, :skipped, keyword_init: true)

  def self.digest(plan)
    Digest::SHA256.hexdigest(plan.rows.map { |r| [ r.line, r.date.iso8601, r.amount, r.status, r.matched_transaction&.id, r.import_id, r.payee, r.rule_payee_id, r.category&.id, r.already_imported ] }.to_json)
  end

  def initialize(budget:, account:, draft:, user:, history:, digest:)
    @budget = budget
    @account = account
    @draft = draft
    @user = user
    @history = history
    @digest = digest.to_s
  end

  ALREADY = "That import was already confirmed or has expired. Choose the file again to preview it.".freeze

  # The draft is claimed first, inside the same database transaction as the
  # plan, the digest check and the writes: one atomic DELETE that only one caller
  # can win. A second submit of the same form (a double click, two tabs) gets
  # zero rows and writes nothing. A failure rolls the claim back with the rest,
  # so the draft stays for a retry.
  def call
    Transaction.transaction do
      raise Refused, ALREADY unless ImportDraft.where(id: @draft.id).delete_all == 1
      write
    end
  end

  private
  def write
    raise Refused, "That account is closed, so nothing was imported." if @account.closed
    settings = @draft.settings
    plan = CsvImport.plan(@draft.data, account: @account, **settings)
    raise Refused, "The preview no longer matches the account, so nothing was imported. Preview the file again." unless ActiveSupport::SecurityUtils.secure_compare(self.class.digest(plan), @digest)
    todo = plan.rows.select(&:writes?)
    raise Refused, "There is nothing to import: every row was skipped." if todo.empty?

    writer = TransactionWriter.new(@budget)
    outcome = Outcome.new(created: 0, matched: 0, skipped: plan.rows.size - todo.size)
    begin
      manual_rows = todo.filter_map(&:matched_transaction)
      manual_ids = manual_rows.map(&:id).sort
      # A matched row that is a transfer or split also changes its pair and lines.
      before_ids = UndoSnapshot.reachable_all(manual_rows) | UndoSnapshot::Ids.new(manual_ids, [])
      before = UndoSnapshot.take(@budget, before_ids)
      match = TransactionMatch.new(@budget, writer)
      new_ids = todo.filter_map { |row| row.status == :matched ? link!(match, row, outcome) : add!(writer, row, outcome) }
      ids = before_ids | UndoSnapshot::Ids.new(new_ids.sort, [])
      after = UndoSnapshot.take(@budget, ids)
      before = UndoSnapshot.blank_new_rows(before, after)
      new_ids.each { |id| before["tx"][id.to_s] = before["tx"][id.to_s].merge("import_id" => nil, "matched_transaction_id" => nil) }
      @history&.record!(kind: :import, before: before, after: after, max_bytes: STEP_MAX_BYTES)
    end
    outcome
  end

    def add!(writer, row, outcome)
      attributes = { "account_id" => @account.public_id, "date" => row.date.iso8601, "amount" => row.amount, "memo" => row.memo,
        "cleared" => "cleared", "approved" => false, "import_id" => row.import_id,
        "import_payee_name" => row.payee, "import_payee_name_original" => row.payee_original || row.payee,
        "payee_id" => row.rule_payee_id, "payee_name" => row.rule_payee_id ? nil : row.payee,
        "category_id" => row.category&.public_id }.compact
      transaction = writer.persist_new!(writer.build(attributes))
      outcome.created += 1
      transaction.id
    rescue TransactionWriter::Invalid => e
      raise Refused, "Line #{row.line}: #{e.message} Nothing was imported."
    end

    def link!(match, row, outcome)
      manual = @budget.transactions.lock.find(row.matched_transaction.id)
      unless manual.deleted == false && manual.import_id.blank? && manual.matched_transaction_id.nil? && manual.cleared != "reconciled"
        raise Refused, "Line #{row.line}: the matching transaction changed, so nothing was imported. Preview the file again."
      end
      bank = @budget.transactions.create!(account: @account, date: row.date, amount: row.amount, memo: row.memo, cleared: "uncleared",
        approved: true, deleted: true, import_id: row.import_id, import_payee_name: row.payee, import_payee_name_original: row.payee)
      match.store!(manual, bank)
      outcome.matched += 1
      bank.id
    end
end
