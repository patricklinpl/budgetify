# The write path for transactions: field assignment, split children,
# linked-transfer mirror and the account and category amount effects. The
# YNAB API controller and the browser editor (#60) both write through it so
# there is one definition of a saved transaction. Lookups are scoped to the
# plan. An invalid input raises Invalid, whose message is the user-facing
# reason; callers inside a database transaction roll back on it.
class TransactionWriter
  class Invalid < StandardError; end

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
  SPLIT_TRANSFER_LOCKED = "This row is the other side of a split transfer in %<account>s. Change or delete it from that split; nothing was changed.".freeze

  # `history` is an UndoHistory for the browser editors. The JSON API passes
  # none, so API writes are not recorded (an Undo slice 1 limitation).
  def initialize(plan, history: nil)
    @plan = plan
    @history = history
  end

  # An unsaved transaction from permitted attributes, with unsaved split
  # children. Nothing is written.
  def build(attributes)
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
    transaction
  end

  # Saves a built transaction and applies its effects. Internal-only options
  # (#66 LOAN-08): extra_rows are additional built rows saved in the same
  # step with their effects applied (a loan payment's estimated-interest and
  # escrow side rows); replacing are existing rows soft-deleted in the same
  # step with their effects reversed (recording actual interest supersedes
  # the month's estimated rows). No API caller passes either.
  def persist_new!(transaction, extra_rows: [], replacing: [])
    track(:create, nil, extra: extra_rows + replacing) do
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
  # extra_rows/replacing are the loan payment editor's estimated-interest
  # and escrow side rows (#66 LOAN-08 Slice B): new rows saved with effects
  # applied, old rows soft-deleted with effects reversed, all in this step.
  def update!(transaction, attributes, rebuild_subs:, move_to_account: nil, extra_rows: [], replacing: [])
    check_date!(attributes["date"])
    raise Invalid, SUB_TOTAL if rebuild_subs && !sub_amounts_valid?(attributes, transaction.amount)
    refuse_counterpart_change!(transaction, attributes, rebuild_subs: rebuild_subs, move_to_account: move_to_account)

    track(:edit, transaction, extra: extra_rows + replacing) do
      apply_all_amounts!(transaction, -1)
      replacing.each do |row|
        apply_all_amounts!(row, -1)
        row.update!(deleted: true)
      end
      if move_to_account
        raise Invalid, "The account_id is not valid." unless @plan.accounts.not_deleted.exists?(move_to_account.id)

        transaction.account = move_to_account
      end
      assign(transaction, attributes)
      raise Invalid, transaction.errors.full_messages.to_sentence unless transaction.save

      rebuild_sub_transactions(transaction, attributes["subtransactions"]) if rebuild_subs
      sync_transfer!(transaction)
      sync_sub_transfers!(transaction)
      apply_all_amounts!(transaction, +1)
      extra_rows.each do |row|
        raise Invalid, row.errors.full_messages.to_sentence unless row.save

        apply_all_amounts!(row, +1)
      end
      transaction
    end
  end

  # replacing joins the payment's estimated-interest and escrow side rows
  # (#66 LOAN-08 Slice B) to the delete as one step.
  def destroy!(transaction, replacing: [])
    refuse_counterpart!(transaction)
    track(:delete, transaction, extra: replacing) do
      apply_all_amounts!(transaction, -1)
      replacing.each do |row|
        apply_all_amounts!(row, -1)
        row.update!(deleted: true)
      end
      transaction.transfer_transaction&.update!(deleted: true)
      sub_transfer_pairs(transaction).each { |pair| pair.update!(deleted: true) }
      transaction.update!(deleted: true)
    end
  end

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
      transaction.payee = payee_named(attributes["payee_name"])
      transaction.transfer_account = nil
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
      unless category.payment?
        # #397 [reference: fixtures/undocumented/transactions/add/inflow_rta.json]
        # "Inflow: Ready to Assign" is selectable only for on-budget cash accounts
        # (checking/savings/cash). Cards/LOC must refuse it (wrong amount until #399);
        # tracking/loan accounts keep present behavior. [engineering] enforce server-side.
        if category.internal?
          allowed = category.name == Budget::INFLOW_CATEGORY_NAME &&
            transaction.account.on_budget? && %w[checking savings cash].include?(transaction.account.type)
          raise Invalid, "The category_id is not valid." unless allowed
        end
        transaction.category = category
      end
    elsif attributes.key?("category_id")
      transaction.category = nil
    end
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
      end
      if sub.transfer_account
        check_sub_transfer!(transaction, sub.transfer_account)
        # A transfer between two on-budget accounts has no category
        # [reference: "Category not needed" on a cash-to-cash transfer].
        next
      end
      if entry["category_id"].present?
        # Credit Card Payment categories are ignored if supplied (spec:
        # SaveSubTransaction.category_id).
        sub_category = @plan.categories.not_deleted.find_by(public_id: entry["category_id"])
        unless sub_category&.payment?
          # #397 [reference/inferred] same rule as parent: internal RTA only for
          # on-budget cash accounts; refuse others server-side.
          if sub_category&.internal?
            allowed = sub_category.name == Budget::INFLOW_CATEGORY_NAME &&
              transaction.account.on_budget? && %w[checking savings cash].include?(transaction.account.type)
            raise Invalid, "The category_id is not valid." unless allowed
          end
          sub.category = sub_category
        end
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
    transaction.sub_transactions.each(&:destroy!)
    build_sub_transactions(transaction, entries)
    transaction.sub_transactions.each { |sub| sub.save! if sub.new_record? }
  end

  # Transfers auto-create and sync the paired transaction in the other
  # account (spec: transfer_account_id / transfer_transaction_id).
  def sync_transfer!(transaction)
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
        pair.update!(transfer_transaction: nil, deleted: true)
        transaction.update_columns(transfer_transaction_id: nil)
      end
      return
    end

    pair ||= @plan.transactions.new(account: transfer_account)
    pair.assign_attributes(
      account: transfer_account,
      date: transaction.date,
      amount: -transaction.amount.to_i,
      memo: transaction.memo,
      cleared: transaction.cleared,
      approved: transaction.approved,
      payee: @plan.payees.not_deleted.find_by(transfer_account_id: transaction.account.id),
      transfer_account: transaction.account
    )
    pair.save!
    pair.update_columns(transfer_transaction_id: transaction.id) if pair.transfer_transaction_id != transaction.id
    transaction.update_columns(transfer_transaction_id: pair.id) if transaction.transfer_transaction_id != pair.id
  end

  # A split child that transfers to another account has its own counterpart
  # row there: the opposite amount on the parent's date, linked from the child
  # (sub.transfer_transaction_id) and carrying the parent account as its
  # transfer account [reference, #60 2026-11-23: a 40 outflow child "Transfer
  # To Cash" put a 40 inflow from Savings in the Cash register]. The memo is
  # the child's, else the parent's; cleared and approved follow the parent,
  # as sync_transfer! mirrors them for an ordinary transfer [engineering].
  # Counterparts of children that no longer transfer are soft-deleted.
  def sync_sub_transfers!(transaction)
    spare = @spare_counterparts || []
    @spare_counterparts = nil
    transaction.sub_transactions.reload.not_deleted.order(:id).each do |sub|
      next if sub.transfer_account.nil?

      pair = @plan.transactions.find_by(id: sub.transfer_transaction_id, deleted: false) if sub.transfer_transaction_id
      pair ||= spare.find { |row| row.account_id == sub.transfer_account_id }.tap { |row| spare.delete(row) }
      pair ||= @plan.transactions.new(account: sub.transfer_account)
      pair.assign_attributes(
        account: sub.transfer_account,
        date: transaction.date,
        amount: -sub.amount.to_i,
        memo: sub.memo.presence || transaction.memo,
        cleared: transaction.cleared,
        approved: transaction.approved,
        payee: transaction.account.transfer_payee,
        transfer_account: transaction.account,
        transfer_transaction: nil,
        category: nil
      )
      pair.save!
      sub.update!(transfer_transaction_id: pair.id) if sub.transfer_transaction_id != pair.id
    end
    spare.each { |row| row.update!(deleted: true) }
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

  # Applies (or reverses, with sign -1) this transaction's account and
  # category effects, its subtransactions', its transfer pair's and its
  # split-transfer children's counterparts'.
  def apply_all_amounts!(transaction, sign)
    transaction.reload
    transaction.apply_amounts!(sign)
    transaction.sub_transactions.not_deleted.each { |sub| apply_sub_amounts(sub, sign) }
    transaction.transfer_transaction&.apply_amounts!(sign)
    sub_transfer_pairs(transaction).each { |pair| pair.apply_amounts!(sign) }
  end

  private
    # Records an Undo step around a browser write. Runs inside the caller's
    # database transaction, so a failed record rolls the write back too.
    def track(kind, transaction, extra: [])
      return yield if @history.nil?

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
      @history.record!(kind: kind, before: UndoSnapshot.blank_new_rows(before, after), after: after)
      result
    end

    def check_sub_transfer!(transaction, target)
      raise Invalid, SUB_TRANSFER_SELF if target.id == transaction.account_id

      eligible = ->(account) { account.on_budget? && SUB_TRANSFER_ACCOUNT_TYPES.include?(account.type) }
      raise Invalid, SUB_TRANSFER_SCOPE unless eligible.(transaction.account) && eligible.(target)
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
        attributes["category_id"].present?
      refuse_counterpart!(transaction) if changed
    end

    def payee_named(name)
      # Matches an existing payee ignoring case, as payee names are unique that way.
      @plan.payees.not_deleted.where("LOWER(name) = ?", name.downcase).first ||
        @plan.payees.create!(name: name)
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
      month_category.activity = month_category.activity.to_i + delta
      month_category.credit_activity = month_category.credit_activity.to_i + delta if sub.parent_transaction.account.credit?
      month_category.save!
    end
end
