# The write path for transactions: field assignment, split children,
# linked-transfer mirror and the account and category amount effects. The
# YNAB API controller and the browser editor (#60) both write through it so
# there is one definition of a saved transaction. Lookups are scoped to the
# plan. An invalid input raises Invalid, whose message is the user-facing
# reason; callers inside a database transaction roll back on it.
class TransactionWriter
  class Invalid < StandardError; end

  # #472 The row was deleted by another request after the caller looked it up.
  # An Invalid, so a caller that shows Invalid as a message shows this one.
  class Gone < Invalid; end

  # #442 A stored total would leave the amount range (AmountRange.check!).
  class OutOfRange < Invalid; end

  GONE = "This transaction was already deleted.".freeze

  FUTURE_DATE = "The transaction date cannot be in the future.".freeze
  BAD_DATE = "The transaction date is not valid; use ISO format (e.g. 2016-12-01).".freeze
  SUB_TOTAL = "The subtransactions must add up to the transaction amount.".freeze
  # Split-transfer children (#60): the audit's reference fixture is a split in
  # one cash account with a child transferring to another (Savings to Cash).
  # Card, loan and tracking accounts on either side are untested in the
  # reference, so they are refused rather than guessed.
  SUB_TRANSFER_ACCOUNT_TYPES = %w[checking savings cash].freeze
  SUB_TRANSFER_SCOPE = "A split row can only transfer between two checking, savings or cash accounts on the plan for now. Nothing was changed.".freeze
  SUB_TRANSFER_SELF = "A split row cannot transfer to the account the split is in. Nothing was changed.".freeze
  NESTED_TRACKING_TRANSFER = "A transfer to tracking can be split into categories, but it cannot contain a transfer line. Nothing was changed.".freeze
  SPLIT_TRANSFER_LOCKED = "This row is the other side of a split transfer in %<account>s. Change or delete it from that split; nothing was changed.".freeze
  # #456 [engineering] The row opposite a split row keeps the split's money:
  # its amount and transfer account are changed from the split. Deleting,
  # unlinking, and a new date, memo, cleared state, approval or flag work from
  # either side. Same wording style as SPLIT_TRANSFER_LOCKED.
  SPLIT_PAIR_LOCKED = "This row is the other side of a split in %<account>s. Change its amount or transfer account from that split; nothing was changed.".freeze
  # #483 A payee name never makes or breaks a transfer; the transfer payee's id
  # (or transfer_account_id) does.
  PAYEE_NAME_TRANSFER = "A payee name cannot make a transfer. To transfer, send the account's transfer payee as payee_id. Nothing was changed.".freeze
  STALE_SPLIT_TRANSFER = "This transaction is now a split. Open the split editor to make changes. Nothing was changed.".freeze
  TRANSFER_RECONCILED = "The other side of this transfer in %<account>s is reconciled. Unreconcile that entry before changing this transfer's date, amount or account. Nothing was changed.".freeze

  # #457 The v1 API's split rules [reference: SaveTransactionWithOptionalFields
  # in test/fixtures/files/ynab_open_api_spec_v1.88.0.yaml: "Splits are not
  # allowed on tracking accounts or on transfers between on-budget accounts; a
  # transfer to a tracking account can be a split", "Updating `subtransactions`
  # on an existing split transaction is not supported and will return an
  # error"]. The writer itself does not apply them (api_rules: false), so the
  # web editors and rows stored earlier keep working.
  SPLIT_LINES_LOCKED = "The subtransactions of an existing split transaction cannot be updated. Nothing was changed.".freeze
  SPLIT_ON_TRACKING = "A split transaction cannot be in a tracking account. Nothing was changed.".freeze
  SPLIT_ON_BUDGET_TRANSFER = "A split transaction cannot be a transfer between two on-budget accounts. Nothing was changed.".freeze

  # #402 A transfer from a cash or credit account into a loan is a loan
  # payment, however it was entered (register, Record Payment, a posted
  # schedule, the v1 API): the writer adds, re-derives and removes the loan's
  # estimated-interest and escrow rows with it [reference:
  # fixtures/undocumented/transfers/add/checking_to_car_loan.json; that the
  # rule does not depend on the entry path is inferred]. A transfer out of a
  # loan, or between two loans, is not a payment [unverified]. A split line
  # cannot transfer to a loan at all (SUB_TRANSFER_SCOPE).
  LOAN_PAYMENT_SOURCE_TYPES = (Account::LOAN_PAYMENT_SOURCES | Account::CREDIT_TYPES).freeze
  # `basis` is what the loan's rows are derived from, read when the payment
  # is looked up (the records change under an edit). A memo, flag, category
  # or cleared change leaves it equal.
  LoanPayment = Data.define(:source, :loan_side, :loan, :basis)

  # `history` is an UndoHistory for the browser editors. The JSON API passes
  # none, so API writes are not recorded (an Undo slice 1 limitation).
  def initialize(plan, history: nil)
    @plan = plan
    @history = history
    @loan_step = LoanStep.new(plan)
  end

  # The loan months this writer's writes touched, for a caller that records
  # its own Undo step (ScheduledEntry).
  attr_reader :loan_step

  # An unsaved transaction from permitted attributes, with unsaved split
  # children. Nothing is written. api_rules is positional: with a keyword, the
  # callers that pass a bare hash would have it read as keywords.
  def build(attributes, api_rules = false)
    raise Invalid, FUTURE_DATE if attributes["date"].blank?
    date = parse_date(attributes["date"])
    raise Invalid, FUTURE_DATE if date > Date.current

    account = @plan.accounts.not_deleted.find_by(public_id: attributes["account_id"])
    raise Invalid, "The account_id is not valid." if account.nil?

    transaction = @plan.transactions.new(account: account)
    assign(transaction, attributes)
    raise Invalid, transaction.errors.full_messages.to_sentence unless transaction.valid?
    raise Invalid, SUB_TOTAL unless sub_amounts_valid?(attributes, transaction.amount)

    build_sub_transactions(transaction, attributes["subtransactions"])
    refuse_api_split!(transaction, attributes) if api_rules && transaction.sub_transactions.any?
    transaction
  end

  # Saves a built transaction and applies its effects, with a loan payment's
  # estimated-interest and escrow rows. Internal-only options (#66 LOAN-08):
  # extra_rows are additional built rows saved in the same step with their
  # effects applied; replacing are existing rows soft-deleted in the same
  # step with their effects reversed (recording actual interest supersedes
  # the month's estimated rows). No API caller passes either.
  def persist_new!(transaction, extra_rows: [], replacing: [])
    @spare_counterparts = nil # never those of an earlier update
    track(:create, nil, extra: extra_rows + replacing) do
      [ transaction, *extra_rows, *replacing ].each { |row| note_loan_months!(row) }
      raise Invalid, transaction.errors.full_messages.to_sentence unless transaction.save

      sync_transfer!(transaction)
      sync_sub_transfers!(transaction)
      apply_all_amounts!(transaction, +1)
      extra_rows.each do |row|
        raise Invalid, row.errors.full_messages.to_sentence unless row.save

        apply_all_amounts!(row, +1)
      end
      replacing.each do |row|
        apply_all_amounts!(row, -1)
        row.update!(deleted: true)
      end
      sync_loan_rows!(transaction, nil, [])
      settle_interest_rows!(transaction, *extra_rows)
      transaction
    end
  end

  # Reverses the old effects, assigns the attributes, saves, re-syncs the
  # transfer pair and applies the new effects. Run it inside a database
  # transaction so a failure after the reversal leaves balances untouched.
  #
  # [engineering] move_to_account MOVES the transaction to another plan
  # account: the reversal above undoes the old account's effects, the new
  # ones apply below, and sync_transfer! re-links the mirror, all inside the
  # same tracked Undo step. It is an internal-only option for the loan
  # payment editor (#66 LOAN-08): it takes an Account record, which no API
  # parameter can supply, so the public update path cannot move rows.
  # A loan payment's estimated-interest and escrow rows are re-derived, moved
  # or removed in the same step (sync_loan_rows!).
  #
  # [engineering] Nothing is ever saved with lines that do not add up to the
  # row: a row with live lines that gets an amount other than its lines' sum
  # and no new lines is refused (#457). A stored split whose lines already
  # differ stays editable in its other fields.
  #
  # api_rules: true applies the v1 rules for an existing split (#457): a
  # different date or amount and a category are ignored, and any subtransactions
  # are refused; and no split may be created on, or turned into, a split on a
  # tracking account or on a transfer between on-budget accounts.
  def update!(transaction, attributes, rebuild_subs:, move_to_account: nil, api_rules: false, confirmed_reconciled_transfer: false)
    ensure_live!(transaction)
    @spare_counterparts = nil # never those of an update that was refused
    refuse_stale_split_transfer!(transaction, attributes) unless rebuild_subs || api_rules
    sets_transfer = attributes["transfer_account_id"].present? || attributes["payee_id"].present?
    own_lines, pair_lines = stored_lines_around(transaction, attributes, own: api_rules || sets_transfer)
    attributes = api_split_attributes(attributes, own_lines) if api_rules
    check_date!(attributes["date"])
    raise Invalid, SUB_TOTAL if rebuild_subs && !sub_amounts_valid?(attributes, transaction.amount)
    refuse_unbalanced_total!(transaction, attributes, own_lines, rebuild_subs: rebuild_subs)
    refuse_counterpart_change!(transaction, attributes, rebuild_subs: rebuild_subs, move_to_account: move_to_account)
    refuse_split_pair_change!(transaction, attributes, pair_lines, move_to_account: move_to_account)
    refuse_api_split_change!(transaction, attributes, was_split: own_lines.any?, rebuild_subs: rebuild_subs) if api_rules
    if sets_transfer && (!rebuild_subs || attributes["subtransactions"].nil?) && own_lines.any?(&:transfer_account_id)
      target = requested_target(transaction, attributes)
      refuse_nested_tracking_transfer!(target) if target != transaction.transfer_account
    end

    track(:edit, transaction) do
      transaction.reload if note_loan_months!(transaction) # noting may have given the payment its request id
      old_payment = loan_payment_of(transaction)
      old_rows = loan_rows_for(transaction)
      @loan_step.watch(old_rows)
      months_of_rows(old_rows).each { |month| @loan_step.note(month) }
      old_interest_month = interest_month(transaction)
      apply_all_amounts!(transaction, -1)
      if move_to_account
        raise Invalid, "The account_id is not valid." unless @plan.accounts.not_deleted.exists?(move_to_account.id)

        transaction.account = move_to_account
      end
      assign(transaction, attributes)
      note_loan_months!(transaction)
      raise Invalid, transaction.errors.full_messages.to_sentence unless transaction.save

      rebuild_sub_transactions(transaction, attributes["subtransactions"]) if rebuild_subs
      clear_line_categories!(transaction) if categoryless_transfer?(transaction)
      sync_transfer!(transaction, confirmed_reconciled_transfer: confirmed_reconciled_transfer)
      sync_sub_transfers!(transaction)
      sync_pair_sub_transfers!(transaction) if pair_lines.any?(&:transfer_account_id)
      apply_all_amounts!(transaction, +1)
      sync_loan_rows!(transaction, old_payment, old_rows)
      new_interest_month = interest_month(transaction)
      if old_interest_month&.key != new_interest_month&.key
        [ old_interest_month, new_interest_month ].compact.sort_by(&:month).each { |month| settle!(month) }
      end
      transaction
    end
  end

  # Deleting either side of a loan payment deletes its estimated-interest and
  # escrow rows in the same step.
  def destroy!(transaction)
    ensure_live!(transaction)
    refuse_counterpart!(transaction)
    track(:delete, transaction) do
      transaction.reload if note_loan_months!(transaction) # noting may have given the payment its request id
      payment = loan_payment_of(transaction)
      rows = loan_rows_for(transaction)
      @loan_step.watch(rows)
      months_of_rows(rows).each { |month| @loan_step.note(month) }
      months = [ interest_month(transaction), (LoanMonth.of(payment.loan.id, payment.loan_side.date) if payment) ].compact
      apply_all_amounts!(transaction, -1)
      remove_loan_rows!(rows)
      retire_pair!(transaction.transfer_transaction)
      sub_transfer_pairs(transaction).each { |pair| pair.update!(deleted: true) }
      transaction.update!(deleted: true)
      (months + months_of_rows(rows)).uniq(&:key).sort_by(&:month).each { |month| settle!(month) }
      transaction
    end
  end

  # Runs a bulk write as ONE Undo step (#416). While the block runs `track`
  # records nothing; at the end one step holds the images of every row, line and
  # counterpart reachable from `rows` before the first write (before) and the
  # same ids plus the rows created, taken after the last write (after). Images
  # are never joined from per-row snapshots: a row's image can change when a
  # later row is written. No step is recorded when nothing changed. A raise
  # inside the block records nothing and leaves the history as it was; run it
  # inside a database transaction so the writes are undone too.
  #
  # [engineering] Undo and Redo apply the whole group or nothing: if one of the
  # rows was changed elsewhere (the API, another tab) since, UndoHistory refuses
  # the whole Undo and writes nothing. The recording does not show this.
  def group!(kind, rows)
    return yield if @history.nil? || @group

    @step_started_at = Time.current
    @loan_step = LoanStep.new(@plan)
    before_ids = UndoSnapshot.reachable_all(rows)
    before = UndoSnapshot.take(@plan, before_ids)
    @group = { created: [] }
    begin
      result = yield
      created = @group[:created]
    ensure
      @group = nil
    end
    ids = before_ids | UndoSnapshot.reachable_all(rows + created)
    after = UndoSnapshot.take(@plan, ids)
    @loan_step.add_to!(before, after)
    before = UndoSnapshot.blank_new_rows(before, after)
    @history.record!(kind: kind, before: before, after: after, max_bytes: CsvImportCommit::STEP_MAX_BYTES) unless before == after
    result
  end

  # The live estimated-interest and escrow rows of the loan payment this row
  # is either side of. They are found by the paying row's loan_request_id.
  def loan_rows_for(transaction)
    sides = [ transaction, transaction.transfer_transaction ].compact
    loans = (sides.map(&:account) + [ transaction.transfer_account ]).compact.select(&:loan?).uniq
    sides.product(loans).flat_map { |row, loan| loan.loan_payment_side_rows_for(row).to_a }.uniq
  end

  def months_of_rows(rows) = rows.map { |row| LoanMonth.of(row.account_id, row.date) }.uniq(&:key)

  # This transaction's own account and category effects and its non-deleted
  # split children's, without the transfer pair. Undo and Redo use it per row.
  def effects!(transaction, sign)
    transaction.reload
    transaction.apply_amounts!(sign)
    transaction.sub_transactions.not_deleted.each { |sub| apply_sub_amounts(sub, sign) }
  end

  def check_date!(value)
    return if value.blank?

    raise Invalid, FUTURE_DATE if parse_date(value) > Date.current
  end

  # Split transactions require the subtransaction amounts to sum to the
  # parent amount (spec: NewTransaction.subtransactions).
  def sub_amounts_valid?(attributes, parent_amount)
    entries = attributes["subtransactions"]
    return true if entries.nil?

    total = entries.sum { |entry| (entry.respond_to?(:[]) ? entry["amount"].to_i : 0) }
    total == (attributes.key?("amount") && !attributes["amount"].nil? ? attributes["amount"].to_i : parent_amount.to_i)
  end

  # Assigns permitted save fields, resolving payee by id or creating by
  # payee_name, category by id, and transfer accounts via the transfer
  # payee (spec: NewTransaction / SaveTransaction).
  def assign(transaction, attributes)
    transaction.date = attributes["date"] if attributes["date"].present?
    transaction.amount = attributes["amount"] if attributes.key?("amount") && !attributes["amount"].nil?
    transaction.memo = attributes["memo"] if attributes.key?("memo")
    transaction.cleared = attributes["cleared"] if attributes["cleared"].present?
    transaction.approved = attributes["approved"] unless attributes["approved"].nil?
    transaction.flag_color = attributes["flag_color"].presence
    transaction.flag_name = attributes["flag_name"]
    transaction.import_id = attributes["import_id"] if attributes["import_id"].present?
    transaction.import_payee_name = attributes["import_payee_name"] if attributes["import_payee_name"].present?
    transaction.import_payee_name_original = attributes["import_payee_name_original"] if attributes["import_payee_name_original"].present?

    if attributes["transfer_account_id"].present?
      transfer_account = @plan.accounts.not_deleted.find_by(public_id: attributes["transfer_account_id"])
      raise Invalid, "The transfer_account_id is not valid." if transfer_account.nil?

      transaction.transfer_account = transfer_account
      transaction.payee = transfer_account.transfer_payee
    elsif attributes["payee_id"].present?
      payee = @plan.payees.not_deleted.find_by(public_id: attributes["payee_id"])
      raise Invalid, "The payee_id is not valid." if payee.nil?

      transaction.payee = payee
      transaction.transfer_account = payee.transfer_account
    elsif attributes["payee_name"].present?
      payee = payee_named(attributes["payee_name"])
      if payee.transfer_account_id
        # Its own transfer payee's name is no change; any other is refused.
        unless transaction.persisted? && payee == transaction.payee && transaction.transfer_account_id == payee.transfer_account_id
          raise Invalid, PAYEE_NAME_TRANSFER
        end
      else
        transaction.payee = payee
        transaction.transfer_account = nil
      end
    elsif attributes.key?("payee_id")
      transaction.payee = nil
      transaction.transfer_account = nil
    end

    if attributes["category_id"].present?
      category = @plan.categories.not_deleted.find_by(public_id: attributes["category_id"])
      raise Invalid, "The category_id is not valid." if category.nil?

      # Credit Card Payment categories are system-managed; a supplied one
      # is ignored, leaving the category unchanged (spec:
      # SaveTransaction.category_id).
      transaction.category = category unless category.payment?
    elsif attributes.key?("category_id")
      transaction.category = nil
    end
    # A supplied category is ignored, and one stored before #437 is cleared
    # by the next save.
    transaction.category = nil if categoryless_transfer?(transaction)
    transaction
  end

  def build_sub_transactions(transaction, entries)
    return if entries.blank?

    entries.each do |entry|
      entry = entry.respond_to?(:permit) ? entry.permit!.to_h : entry.to_h
      sub = transaction.sub_transactions.build(amount: entry["amount"], memo: entry["memo"])
      if entry["transfer_account_id"].present?
        target = @plan.accounts.not_deleted.find_by(public_id: entry["transfer_account_id"])
        raise Invalid, "The transfer_account_id is not valid." if target.nil?

        sub.transfer_account = target
        sub.payee = target.transfer_payee
      elsif entry["payee_id"].present?
        sub.payee = @plan.payees.not_deleted.find_by(public_id: entry["payee_id"])
        # A transfer payee makes the child a split transfer, as on the parent
        # (spec: SubTransaction.transfer_account_id).
        sub.transfer_account = sub.payee&.transfer_account
      elsif entry["payee_name"].present?
        sub.payee = payee_named(entry["payee_name"])
        raise Invalid, PAYEE_NAME_TRANSFER if sub.payee.transfer_account_id
      end
      if sub.transfer_account
        check_sub_transfer!(transaction, sub.transfer_account)
        # A transfer between two on-budget accounts has no category
        # [reference: "Category not needed" on a cash-to-cash transfer].
        next
      end
      next if categoryless_transfer?(transaction)

      if entry["category_id"].present?
        # Credit Card Payment categories are ignored if supplied (spec:
        # SaveSubTransaction.category_id).
        sub_category = @plan.categories.not_deleted.find_by(public_id: entry["category_id"])
        sub.category = sub_category unless sub_category&.payment?
      end
    end
  end

  def rebuild_sub_transactions(transaction, entries)
    return if entries.nil?

    # The old children's transfer counterparts (whose effects the caller has
    # already reversed) are kept aside: sync_sub_transfers! reuses one for a
    # new child transferring to the same account, so its id survives an edit,
    # and soft-deletes the rest.
    @spare_counterparts = sub_transfer_pairs(transaction)
    # Keep the old public ids with a fresh cursor so v1 clients can remove
    # replaced rows. They no longer belong to the live association.
    transaction.sub_transactions.each { |sub| sub.update!(deleted: true) }
    transaction.sub_transactions.reset
    build_sub_transactions(transaction, entries)
    transaction.sub_transactions.each { |sub| sub.save! if sub.new_record? }
  end

  # Transfers auto-create and sync the paired transaction in the other
  # account (spec: transfer_account_id / transfer_transaction_id).
  def sync_transfer!(transaction, confirmed_reconciled_transfer: false)
    # The other side of a split transfer is kept by its split child
    # (sync_sub_transfers!), never paired here.
    return if split_transfer_source(transaction)

    transfer_account = transaction.transfer_account
    pair = transaction.transfer_transaction
    if transfer_account.nil?
      # Unlinked from a transfer: the mirror is soft-deleted (its amounts
      # were already reversed by the caller) rather than left live with a
      # stale amount.
      if pair
        refuse_reconciled_mirror!(pair) unless confirmed_reconciled_transfer
        sub_transfer_pairs(pair).each { |row| refuse_reconciled_mirror!(row) }
        retire_pair!(pair, unlink: true)
        transaction.update_columns(transfer_transaction_id: nil)
      end
      return
    end

    pair ||= @plan.transactions.new(account: transfer_account)
    # #456 A transfer keeps its category only on its on-budget side: a pair
    # that moves into a tracking account (or a loan) loses its category too.
    # The caller has already taken the pair's own and its lines' activity back
    # (apply_all_amounts!), so clearing here returns nothing a second time.
    if categoryless_transfer?(transaction) || (pair.persisted? && pair.account_id != transfer_account.id && !budget_side?(transfer_account))
      pair.sub_transactions.not_deleted.where.not(category_id: nil).each { |sub| sub.update!(category: nil) }
      pair.category = nil
    end
    pair.assign_attributes(
      account: transfer_account,
      date: transaction.date,
      amount: -transaction.amount.to_i,
      memo: transaction.memo,
      approved: transaction.approved,
      payee: @plan.payees.not_deleted.find_by(transfer_account_id: transaction.account.id),
      transfer_account: transaction.account
    )
    keep_mirror_cleared_state!(pair, transaction.cleared, confirmed: confirmed_reconciled_transfer)
    pair.save!
    pair.update_columns(transfer_transaction_id: transaction.id) if pair.transfer_transaction_id != transaction.id
    transaction.update_columns(transfer_transaction_id: pair.id) if transaction.transfer_transaction_id != pair.id
  end

  # A split child that transfers to another account has its own counterpart
  # row there: the opposite amount on the parent's date, linked from the child
  # (sub.transfer_transaction_id) and carrying the parent account as its
  # transfer account [reference, #60 2026-11-23: a 40 outflow child "Transfer
  # To Cash" put a 40 inflow from Savings in the Cash register]. The memo is
  # the child's, else the parent's. Approval still follows the parent
  # [engineering]; an existing counterpart keeps its own cleared state (#496).
  # Counterparts of children that no longer transfer are soft-deleted.
  def sync_sub_transfers!(transaction)
    spare = @spare_counterparts || []
    @spare_counterparts = nil
    transaction.sub_transactions.reload.not_deleted.order(:id).each do |sub|
      next if sub.transfer_account.nil?

      pair = @plan.transactions.find_by(id: sub.transfer_transaction_id, deleted: false) if sub.transfer_transaction_id
      pair ||= reuse_split_mirror(spare, sub)
      pair ||= @plan.transactions.new(account: sub.transfer_account)
      pair.assign_attributes(
        account: sub.transfer_account,
        date: transaction.date,
        amount: -sub.amount.to_i,
        memo: sub.memo.presence || transaction.memo,
        approved: transaction.approved,
        payee: transaction.account.transfer_payee,
        transfer_account: transaction.account,
        transfer_transaction: nil,
        category: nil
      )
      keep_mirror_cleared_state!(pair, transaction.cleared)
      pair.save!
      sub.update!(transfer_transaction_id: pair.id) if sub.transfer_transaction_id != pair.id
    end
    spare.each do |row|
      refuse_reconciled_mirror!(row)
      row.update!(deleted: true)
    end
  end

  # Live counterpart rows of this transaction's split-transfer children.
  def sub_transfer_pairs(transaction)
    ids = SubTransaction.where(transaction_id: transaction.id, deleted: false).where.not(transfer_transaction_id: nil).pluck(:transfer_transaction_id)
    ids.empty? ? [] : @plan.transactions.where(id: ids, deleted: false).to_a
  end

  # The split child whose counterpart this row is, or nil.
  def split_transfer_source(transaction)
    return nil if transaction.id.nil?

    SubTransaction.not_deleted.find_by(transfer_transaction_id: transaction.id)
  end

  # #415 Approve: sets the approval mark and nothing else. No date, amount,
  # category, payee, activity, balance or loan interest is written or derived
  # again; each changed row is saved once, so it gets its own new knowledge value.
  # The other side of a transfer, and the counterparts of a split's transfer
  # lines, follow as sync_transfer! mirrors approval for an edit [engineering].
  # Returns false when the row was already approved. Run inside group! (one
  # Undo step) and a database transaction.
  def approve!(transaction)
    return false if transaction.approved

    mirrored_rows(transaction).each { |row| row.update!(approved: true) unless row.approved }
    true
  end

  # #415 Changes the cleared state of a live row with its balances: the row's
  # effects are taken back, the state is written on that row ONLY, and the
  # effects are applied again. The other side of a transfer and the counterparts
  # of split transfer lines keep their own state: [reference]
  # fixtures/undocumented/loans/payment/record_payment_from_checking.json shows
  # the two sides of a transfer with different cleared states. `approved` is
  # written too when given, on that row only, as an import match does on main.
  # Used by match and unmatch.
  def set_cleared!(transaction, cleared, approved: nil)
    apply_all_amounts!(transaction, -1)
    attributes = { cleared: cleared }
    attributes[:approved] = approved unless approved.nil?
    transaction.update!(attributes)
    apply_all_amounts!(transaction, +1)
  end

  # The payee of that name (found ignoring case, or created), for a caller that
  # sets a payee from a bank's text. Nil for a blank name.
  def payee_for(name)
    name.present? ? payee_named(name) : nil
  end

  # The row and the live rows that mirror its cleared and approved state: the
  # other side of a transfer and the counterparts of split transfer lines.
  def mirrored_rows(transaction)
    pair = transaction.transfer_transaction
    [ transaction, (pair unless pair.nil? || pair.deleted), *sub_transfer_pairs(transaction) ].compact
  end

  # Applies (or reverses, with sign -1) this transaction's account and
  # category effects, its subtransactions', its transfer pair's (and the pair's
  # own subtransactions') and the counterparts of split-transfer children of
  # either (#456: the pair may be the split).
  def apply_all_amounts!(transaction, sign)
    transaction.reload
    transaction.apply_amounts!(sign)
    counterpart_ids = apply_line_amounts(transaction, sign)
    pair = transaction.transfer_transaction
    if pair
      pair.apply_amounts!(sign)
      counterpart_ids += apply_line_amounts(pair, sign)
    end
    @plan.transactions.where(id: counterpart_ids, deleted: false).each { |row| row.apply_amounts!(sign) } if counterpart_ids.any?
  end

  private
    # New pairs keep the existing creation default. An edit to an already
    # linked row never changes the other account's cleared state (#496).
    # [engineering] A reconciled entry on the other side must not be moved
    # or changed financially by this edit. The caller rolls back on refusal.
    def keep_mirror_cleared_state!(pair, initial_state, confirmed: false)
      if pair.new_record?
        pair.cleared = initial_state
      elsif !confirmed && %w[account_id transfer_account_id amount date].any? { |key| pair.will_save_change_to_attribute?(key) }
        refuse_reconciled_mirror!(pair)
      end
    end

    def refuse_reconciled_mirror!(pair)
      return if pair.cleared != "reconciled"

      account = @plan.accounts.find(pair.account_id_in_database)
      raise Invalid, format(TRANSFER_RECONCILED, account: account.name)
    end

    # Rebuilding split lines discards their internal ids. Prefer a matching
    # amount to keep reordered transfer counterparts in the right place. A
    # reconciled counterpart is never reused for a different amount; if no
    # remaining line matches it, the edit will be refused before it retires.
    def reuse_split_mirror(spare, sub)
      candidates = spare.select { |row| row.account_id == sub.transfer_account_id }
      pair = candidates.find { |row| row.amount == -sub.amount.to_i } || candidates.find { |row| row.cleared != "reconciled" }
      spare.delete(pair) if pair
      pair
    end

    # Applies the live lines of one row, and returns the ids of the counterpart
    # rows of those that transfer.
    def apply_line_amounts(parent, sign)
      lines = parent.sub_transactions.not_deleted.includes(:category).to_a
      lines.each do |sub|
        sub.association(:parent_transaction).target = parent
        apply_sub_amounts(sub, sign)
      end
      lines.filter_map(&:transfer_transaction_id)
    end

    # A pair is retired with the counterparts of its own split transfers.
    def retire_pair!(pair, unlink: false)
      return if pair.nil?

      sub_transfer_pairs(pair).each { |row| row.update!(deleted: true) }
      pair.update!(unlink ? { transfer_transaction: nil, deleted: true } : { deleted: true })
    end

    # An account whose rows can carry categories: on the budget and not a loan.
    # [engineering] The code's on_budget? alone calls a loan on-budget when the
    # flag is set; the category rules (categoryless_transfer?) already treat a
    # loan as outside the budget, and so do the split rules here.
    def budget_side?(account)
      account.on_budget? && !account.loan?
    end

    # #483 [engineering] The register routes already-split rows to the split
    # editor, but another save can add lines after that routing check. Do
    # not turn the newly split row into a categoryless transfer. Inspect the
    # live lines after ensure_live! and before reversing or stamping anything.
    # An already-linked split transfer is a different path, not a conversion.
    def refuse_stale_split_transfer!(transaction, attributes)
      return if transaction.transfer_account_id.present? || attributes["transfer_account_id"].blank?
      return unless budget_side?(transaction.account)
      return unless SubTransaction.uncached { transaction.sub_transactions.not_deleted.exists? }

      target = requested_target(transaction, attributes)
      return if target.nil? || !budget_side?(target)

      raise Invalid, STALE_SPLIT_TRANSFER
    end

    # #457 [engineering] The sum of a row's lines is its amount. An amount that
    # differs from both the stored one and the lines' sum, sent without new
    # lines, would leave the lines short or long. One that equals the stored
    # amount (an edit of another field) is not refused, so a stored split that
    # was already off stays editable.
    def refuse_unbalanced_total!(transaction, attributes, own_lines, rebuild_subs:)
      return if own_lines.empty? || (rebuild_subs && !attributes["subtransactions"].nil?)
      return if attributes["amount"].nil? || attributes["amount"].to_i == transaction.amount.to_i

      raise Invalid, SUB_TOTAL unless attributes["amount"].to_i == own_lines.sum(&:amount)
    end

    # The stored lines the update checks, read in one query: the row's own, when
    # the update gives it another amount, and those of the row opposite it, when
    # that is a split. A write that needs neither reads nothing.
    def stored_lines_around(transaction, attributes, own: false)
      amount_changes = !attributes["amount"].nil? && attributes["amount"].to_i != transaction.amount.to_i
      ids = [ (transaction.id if own || amount_changes), transaction.transfer_transaction_id ].compact
      return [ [], [] ] if ids.empty?

      lines = SubTransaction.not_deleted.joins(:parent_transaction).where(transactions: { id: ids, deleted: false }).to_a
      lines.partition { |line| line.transaction_id == transaction.id }
    end

    # #456 The row opposite a split: its amount or its transfer account would
    # leave the split's lines short, so they change from the split.
    def refuse_split_pair_change!(transaction, attributes, pair_lines, move_to_account:)
      return if pair_lines.empty?

      changed = move_to_account ||
        (attributes.key?("amount") && !attributes["amount"].nil? && attributes["amount"].to_i != transaction.amount.to_i) ||
        requested_target(transaction, attributes) != transaction.transfer_account
      raise Invalid, format(SPLIT_PAIR_LOCKED, account: pair_lines.first.parent_transaction.account.name) if changed
    end

    # The counterparts of the split row opposite this one follow its date,
    # approval and memo, but keep their own cleared states (#496).
    def sync_pair_sub_transfers!(transaction)
      pair = transaction.reload.transfer_transaction
      sync_sub_transfers!(pair) if pair && !pair.deleted
    end

    # The account a save would transfer to: the given account when it names
    # one, nil when it unlinks, and the current one when it says nothing.
    def requested_target(transaction, attributes)
      if attributes["transfer_account_id"].present?
        @plan.accounts.not_deleted.find_by(public_id: attributes["transfer_account_id"])
      elsif attributes["payee_id"].present?
        @plan.payees.not_deleted.find_by(public_id: attributes["payee_id"])&.transfer_account
      elsif attributes["payee_name"].present?
        # The row's own transfer payee name keeps its transfer (#483).
        named = @plan.payees.not_deleted.named(attributes["payee_name"]).first
        named && named == transaction.payee && transaction.transfer_account_id && named.transfer_account_id == transaction.transfer_account_id ? transaction.transfer_account : nil
      elsif attributes.key?("payee_id")
        nil
      else
        transaction.transfer_account
      end
    end

    # The v1 rule for the attributes of an existing split: date, amount and
    # category are ignored, lines are refused [reference].
    def api_split_attributes(attributes, own_lines)
      return attributes if own_lines.empty?
      raise Invalid, SPLIT_LINES_LOCKED unless attributes["subtransactions"].nil?

      attributes.except("date", "amount", "category_id")
    end

    # #457 [reference] Refuses a split on a tracking account and on a transfer
    # between on-budget accounts. A split that is already stored that way and
    # keeps its transfer account is left alone.
    def refuse_api_split_change!(transaction, attributes, was_split:, rebuild_subs:)
      is_split = was_split || (rebuild_subs && attributes["subtransactions"].present?)
      return unless is_split

      named = named_transfer_account(attributes)
      target = named || requested_target(transaction, attributes)
      refusal = api_split_refusal(transaction.account, target)
      return if refusal.nil?
      # Stored that way already: unlinking a split on a tracking account does not
      # make it one, and an on-budget transfer keeps its account.
      return if was_split && (refusal == SPLIT_ON_TRACKING || (named.nil? && target == transaction.transfer_account))

      raise Invalid, refusal
    end

    def refuse_api_split!(transaction, attributes)
      refusal = api_split_refusal(transaction.account, transaction.transfer_account || named_transfer_account(attributes))
      raise Invalid, refusal if refusal
    end

    # The account of the transfer payee a payee_name names, when the name is
    # what picks the payee (the spec uses it only without a payee_id). The
    # writer makes no transfer from a name, but a split with the payee of an
    # on-budget transfer is refused like one that names its id (#457).
    def named_transfer_account(attributes)
      return if attributes["transfer_account_id"].present? || attributes["payee_id"].present? || attributes["payee_name"].blank?

      @plan.payees.not_deleted.named(attributes["payee_name"]).where.not(transfer_account_id: nil).first&.transfer_account
    end

    def api_split_refusal(account, target)
      if !budget_side?(account)
        SPLIT_ON_TRACKING
      elsif target && budget_side?(target)
        SPLIT_ON_BUDGET_TRANSFER
      end
    end

    # #472 [engineering] The caller's lookup ran before its database
    # transaction began, so another request may have deleted or changed the row
    # since. Read it again, past the query cache, inside the transaction (Rails
    # opens it with BEGIN IMMEDIATE, so nothing changes after this read), before
    # anything is validated, snapshotted or reversed. A deleted row is refused;
    # for any other, the checks and the write use what is stored now, so a split
    # and another amount sent at the same time cannot both be saved (#457).
    def ensure_live!(transaction)
      Transaction.uncached { transaction.reload }
      raise Gone, GONE if transaction.deleted
    rescue ActiveRecord::RecordNotFound
      raise Gone, GONE
    end

    # A transfer between two on-budget accounts has no category, on either
    # side, however the row is saved (#437) [reference: "Category not needed",
    # fixtures/undocumented/transfers/add/checking_to_budget_account.json; that
    # the same holds for a card on either side is inferred]. A category there
    # would count the money twice: in the category, and again in the transfer
    # itself. Transfers to tracking accounts and loans keep their category.
    def categoryless_transfer?(transaction)
      accounts = [ transaction.account, transaction.transfer_account ]
      accounts.all? { |account| account&.on_budget? && !account.loan? }
    end

    def clear_line_categories!(transaction)
      transaction.sub_transactions.reload.not_deleted.where.not(category_id: nil).each { |sub| sub.update!(category: nil) }
    end

    # The loan payment this row is either side of, or nil.
    def loan_payment_of(transaction)
      pair = transaction.transfer_transaction
      return nil if transaction.transfer_account_id.nil? || pair.nil? || pair.deleted

      loan_side, source = transaction.account.loan? ? [ transaction, pair ] : [ pair, transaction ]
      loan = loan_side.account
      return nil unless loan.loan? && LOAN_PAYMENT_SOURCE_TYPES.include?(source.account.type) && loan_side.amount.to_i.positive?

      LoanPayment.new(source: source, loan_side: loan_side, loan: loan,
        basis: [ loan.id, source.account_id, loan_side.amount.to_i, loan_side.date ].freeze)
    end

    # Notes the loan months this row is, or is about to be, a payment or
    # recorded interest in, before anything in them changes.
    def note_loan_months!(row)
      accounts = if row.loan_kind == "interest"
        [ row.account ]
      elsif row.loan_kind.nil? && (row.transfer_account_id || row.transfer_transaction_id)
        [ row.account, row.transfer_account, row.transfer_transaction&.account ]
      else
        []
      end
      loans = accounts.compact.select(&:loan?).uniq
      loans.each { |loan| @loan_step.note(LoanMonth.of(loan.id, row.date), link: true) }
      loans.any?
    end

    # The loan month a recorded Interest row is in, or nil.
    def interest_month(row)
      LoanMonth.of(row.account_id, row.date) if row.loan_kind == "interest"
    end

    def settle_interest_rows!(*rows)
      rows.filter_map { |row| interest_month(row) }.uniq(&:key).each { |month| settle!(month) }
    end

    # Brings the loan's rows in step with a payment that was just written.
    # `before` and `old_rows` describe it as it was (nil and [] for a new
    # row).
    #
    # [engineering] the rows are derived again only when the payment's amount,
    # date or accounts changed, so a memo-only edit changes no balance, also
    # for an older transfer that never had rows. Otherwise they only take the
    # loan side's cleared state [reference for uncleared:
    # fixtures/undocumented/loans/payoff/transfer_full_balance.json].
    #
    # A payment that stays in its loan and month starts from the rows it has;
    # any other loses them. Then each month it left or entered is settled, the
    # earlier one first, since it moves the later one's starting balance. A
    # later month that was not touched is not derived again (#436).
    def sync_loan_rows!(transaction, before, old_rows)
      payment = loan_payment_of(transaction.reload)
      if before&.basis == payment&.basis
        old_rows.each { |row| follow_cleared!(row, payment.loan_side) } if payment
        return
      end

      old_month = LoanMonth.of(before.loan.id, before.basis.last) if before
      new_month = LoanMonth.of(payment.loan.id, payment.loan_side.date) if payment
      kept = old_rows.select { |row| new_month && row.account_id == new_month.loan_id && new_month.month.all_month.cover?(row.date) }
      kept = [] unless old_month&.key == new_month&.key
      gone = old_rows - kept
      remove_loan_rows!(gone)

      held_rows = payment && old_rows.any? { |row| row.account_id == payment.loan.id }
      [ old_month, new_month, *months_of_rows(gone) ].compact.uniq(&:key).sort_by(&:month).each do |month|
        if month.key == new_month&.key
          settle!(month, written: payment.loan_side.id, written_held_rows: held_rows)
        else
          settle!(month)
        end
      end
      disarm_transient_payoff!(payment.loan) if payment
    end

    # Restores the month rule in one loan month, changing as few rows as it
    # can (LoanMonth#plan).
    def settle!(month, written: nil, written_held_rows: false)
      @loan_step.note(month)
      month.plan(written: written, written_held_rows: written_held_rows).each do |side, amounts|
        rows = month.rows_of(side)
        { "interest_estimated" => amounts[:interest], "escrow" => amounts[:escrow] }.each do |kind, amount|
          set_side_rows!(side, rows.select { |row| row.loan_kind == kind }, kind, amount, written: side.id == written)
        end
      end
    end

    def set_side_rows!(side, rows, kind, amount, written:)
      if -rows.sum(&:amount) == amount && (!written || rows.all? { |row| row.date == side.date })
        rows.each { |row| follow_cleared!(row, side) } if written
        return
      end

      # A row that changes is replaced; the old one stays soft-deleted.
      remove_loan_rows!(rows)
      return if amount.zero?

      # The rows are found again by the paying row's id, so a payment that
      # has none (an older transfer, or any new one but Record Payment's)
      # gets one first.
      source = side.transfer_transaction
      source.update!(loan_request_id: SecureRandom.uuid) if source.loan_request_id.blank?
      cleared = written || rows.empty? ? side.cleared : rows.first.cleared
      row = side.account.build_loan_payment_side_row(kind, amount, side.date, source.loan_request_id, cleared)
      raise Invalid, row.errors.full_messages.to_sentence unless row.save

      @loan_step.created(row)
      apply_all_amounts!(row, +1)
    end

    def remove_loan_rows!(rows)
      rows.each do |row|
        apply_all_amounts!(row, -1)
        row.update!(deleted: true)
      end
    end

    def follow_cleared!(row, loan_side)
      return if row.deleted
      return if row.cleared == loan_side.cleared

      apply_all_amounts!(row, -1)
      row.update!(cleared: loan_side.cleared)
      apply_all_amounts!(row, +1)
    end

    # The payment is applied before its rows, so a transfer of exactly the
    # amount owed passes through 0.00, which arms the payoff celebration. The
    # loan is not paid off while it still owes the held-back interest.
    def disarm_transient_payoff!(loan)
      loan.reload
      return if loan.paid_off_at.nil? || loan.paid_off_at < @step_started_at || loan.balance.zero?

      loan.update!(paid_off_at: nil)
    end

    # Records an Undo step around a browser write. Runs inside the caller's
    # database transaction, so a failed record rolls the write back too. A
    # loan's held-back rows the block changes join the step through loan_step.
    def track(kind, transaction, extra: [])
      @step_started_at = Time.current
      return yield if @history.nil?
      return track_in_group(extra) { yield } if @group

      @loan_step = LoanStep.new(@plan)
      # extra rows join the step's snapshots so one Undo reverts the whole
      # operation; unsaved rows contribute no ids until after the yield.
      extra_before = extra.reduce(UndoSnapshot::Ids.new([], [])) { |memo, row| memo | UndoSnapshot.reachable(row) }
      before_ids = UndoSnapshot.reachable(transaction) | extra_before
      before_ids = UndoSnapshot::Ids.new(before_ids.tx.compact, before_ids.sub.compact)
      before = UndoSnapshot.take(@plan, before_ids)
      result = yield
      ids = before_ids | UndoSnapshot.reachable(result.is_a?(Transaction) ? result : transaction)
      ids = extra.reduce(ids) { |memo, row| memo | UndoSnapshot.reachable(row) }
      ids = UndoSnapshot::Ids.new(ids.tx.compact, ids.sub.compact)
      after = UndoSnapshot.take(@plan, ids)
      @loan_step.add_to!(before, after)
      @history.record!(kind: kind, before: UndoSnapshot.blank_new_rows(before, after), after: after)
      result
    end

    # Inside group!: the write is part of the group's one step. Rows it
    # creates are remembered so the group's after image holds them.
    def track_in_group(extra)
      result = yield
      @group[:created].concat([ (result if result.is_a?(Transaction)), *extra ].compact.select(&:persisted?))
      result
    end

    # #483 [engineering] The parent already moves the whole amount, so a child
    # must not create a second counterpart. This is a tracking transfer rule,
    # not a ban on categorical splits or on ordinary cash split transfers.
    def refuse_nested_tracking_transfer!(target)
      raise Invalid, NESTED_TRACKING_TRANSFER if target&.tracking? && !target.loan?
    end

    def check_sub_transfer!(transaction, target)
      raise Invalid, SUB_TRANSFER_SELF if target.id == transaction.account_id

      eligible = ->(account) { account.on_budget? && SUB_TRANSFER_ACCOUNT_TYPES.include?(account.type) }
      raise Invalid, SUB_TRANSFER_SCOPE unless eligible.(transaction.account) && eligible.(target)

      refuse_nested_tracking_transfer!(transaction.transfer_account)
    end

    # [engineering, reference untested] the counterpart of a split transfer
    # follows its split child: its amount, date, payee, category and account
    # are changed or deleted only through the split, so the pair cannot drift.
    # Memo, cleared, approved and flags stay editable on this side.
    def refuse_counterpart!(transaction)
      source = split_transfer_source(transaction)
      raise Invalid, format(SPLIT_TRANSFER_LOCKED, account: source.parent_transaction.account.name) if source
    end

    def refuse_counterpart_change!(transaction, attributes, rebuild_subs:, move_to_account:)
      return unless split_transfer_source(transaction)

      changed = move_to_account ||
        (rebuild_subs && !attributes["subtransactions"].nil?) ||
        (attributes.key?("amount") && !attributes["amount"].nil? && attributes["amount"].to_i != transaction.amount.to_i) ||
        (attributes["date"].present? && parse_date(attributes["date"]) != transaction.date) ||
        (attributes["transfer_account_id"].present? && attributes["transfer_account_id"] != transaction.transfer_account&.public_id) ||
        (attributes["payee_id"].present? && attributes["payee_id"] != transaction.payee&.public_id) ||
        (attributes.key?("payee_id") && attributes["payee_id"].nil? && attributes["payee_name"].blank? && attributes["transfer_account_id"].blank?) ||
        (attributes["payee_name"].present? && attributes["transfer_account_id"].blank? && !attributes["payee_name"].casecmp?(transaction.payee&.name.to_s)) ||
        (attributes["category_id"].present? && !categoryless_transfer?(transaction))
      refuse_counterpart!(transaction) if changed
    end

    def payee_named(name)
      # Matches an existing payee ignoring case, as payee names are unique that way.
      @plan.payees.not_deleted.find_or_create_named!(name)
    rescue ActiveRecord::RecordInvalid => e
      raise Invalid, e.record.errors.full_messages.to_sentence
    end

    def parse_date(value)
      Date.iso8601(value.to_s)
    rescue ArgumentError, TypeError
      raise Invalid, BAD_DATE
    end

    def apply_sub_amounts(sub, sign)
      return if sub.category.nil?

      delta = sub.amount.to_i * sign
      month_category = sub.category.month_category_for(sub.parent_transaction.month)
      month_category.apply_activity_delta!(delta, credit: sub.parent_transaction.account.credit?)
    end
end
