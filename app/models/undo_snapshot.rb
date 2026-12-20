# Before and after images of the rows one Undo step touched: the transaction,
# its linked transfer pair and its split children. A row that does not exist
# is nil. Only the listed fields are stored and compared (the stale check).
module UndoSnapshot
  TX_FIELDS = %w[
    public_id account_id date amount memo cleared approved flag_color flag_name payee_id category_id
    transfer_account_id transfer_transaction_id matched_transaction_id import_id debt_transaction_type opening_balance deleted
  ].freeze
  # Scheduled-transaction fields an Enter Now step guards and restores (#61).
  # Every field the entry copies or relies on, so an edit of any of them after
  # the step makes Undo refuse instead of silently reverting around it.
  SCHED_FIELDS = %w[date_first account_id payee_id category_id transfer_account_id amount memo flag_color frequency date_next deleted].freeze
  # Reset Available Amount (#58): the figures a reset step relies on, guarded
  # but only "assigned" is ever written back. Available carries forward from
  # earlier months, so it is guarded as well as assigned and activity.
  RESET_FIELDS = %w[assigned activity available hidden internal payment_account_id deleted].freeze
  # Target configuration (#58 TARGET-03): the goal fields a target change
  # writes. Undo and Redo write exactly these back, nothing else.
  TARGET_FIELDS = %w[goal_type goal_target goal_target_date goal_cadence goal_cadence_frequency goal_day goal_creation_month goal_created_on goal_needs_whole_amount].freeze
  SUB_FIELDS = %w[public_id transaction_id amount memo payee_id category_id transfer_account_id transfer_transaction_id deleted].freeze
  # A schedule's split lines (#407), as { schedule id => { line id => fields } }
  # of its live lines. Not "ssub": a payee-combine step uses that key for ids.
  LINES_KEY = "schedlines".freeze
  SCHED_LINE_FIELDS = %w[public_id scheduled_transaction_id amount memo payee_id category_id transfer_account_id deleted].freeze

  Ids = Struct.new(:tx, :sub) do
    def |(other) = Ids.new((tx | other.tx).sort, (sub | other.sub).sort)
  end

  module_function

  # Ids of the transaction, its transfer pair, all split children of both and
  # the counterpart rows of split-transfer children (#60).
  def reachable(transaction)
    return Ids.new([], []) if transaction.nil?

    txs = [ transaction, transaction.transfer_transaction ].compact
    # An unsaved row contributes no id yet; track unions again after the save.
    tx_ids = txs.map(&:id).compact
    subs = SubTransaction.not_deleted.where(transaction_id: tx_ids)
    counterparts = subs.where.not(transfer_transaction_id: nil).pluck(:transfer_transaction_id)
    Ids.new((tx_ids | counterparts).sort, subs.pluck(:id).sort)
  end

  # The same ids as `reachable` for many rows, in one query set instead of
  # several per row (#416).
  def reachable_all(transactions)
    rows = transactions.compact.select(&:persisted?)
    return Ids.new([], []) if rows.empty?

    pair_ids = rows.filter_map(&:transfer_transaction_id)
    tx_ids = (rows.map(&:id) | pair_ids).sort
    subs = SubTransaction.not_deleted.where(transaction_id: tx_ids).pluck(:id, :transfer_transaction_id)
    Ids.new((tx_ids | subs.filter_map(&:last)).sort, subs.map(&:first).sort)
  end

  def take(budget, ids)
    txs = budget.transactions.where(id: ids.tx).index_by(&:id)
    subs = SubTransaction.where(id: ids.sub, transaction_id: budget.transactions.select(:id)).index_by(&:id)
    {
      "tx" => ids.tx.to_h { |id| [ id.to_s, txs[id]&.attributes&.slice(*TX_FIELDS)&.as_json ] },
      "sub" => ids.sub.to_h { |id| [ id.to_s, subs[id]&.attributes&.slice(*SUB_FIELDS)&.as_json ] }
    }
  end

  def lines_image(scheduled_ids)
    lines = ScheduledSubTransaction.not_deleted.where(scheduled_transaction_id: scheduled_ids).order(:id).group_by(&:scheduled_transaction_id)
    scheduled_ids.to_h do |id|
      [ id.to_s, (lines[id.to_i] || []).to_h { |line| [ line.id.to_s, line.attributes.slice(*SCHED_LINE_FIELDS).as_json ] } ]
    end
  end

  # Image of one category's reset figures for a month (see RESET_FIELDS).
  def reset_image(category, month)
    data = CategorySerializer.as_json(category.reload, month: month)
    figures = { "assigned" => data[:budgeted].to_i, "activity" => data[:activity].to_i, "available" => data[:balance].to_i,
                "hidden" => category.hidden, "internal" => category.internal, "payment_account_id" => category.payment_account_id,
                "deleted" => category.deleted }
    { "month" => month.iso8601, "cat" => { category.id.to_s => figures.slice(*RESET_FIELDS) } }
  end

  # Assigned of the given categories for a month (#408): the only figure an
  # assign, move or cover step guards and writes back. Read uncached, so the
  # step's image is what is stored now.
  def assign_image(categories, month)
    MonthCategory.uncached do
      cats = categories.to_h do |category|
        [ category.id.to_s, { "assigned" => MonthCategory.find_by(category_id: category.id, month: month)&.budgeted.to_i } ]
      end
      { "assign" => { "month" => month.iso8601, "cat" => cats } }
    end
  end

  # The account's reconciled stamp (#63 REC-06): a reconcile step guards it and
  # Undo or Redo writes it back, so Undo of a re-reconciliation shows the
  # earlier "Reconciled ... ago" again.
  def reconciled_image(account)
    { "acct" => { account.id.to_s => { "last_reconciled_at" => account.reconciled_stamp.presence } } }
  end

  # Image of one category's snooze flag for a month (#58 TARGET-02): guarded
  # like every other step, only the flag is written back.
  def snooze_image(category, month)
    entry = category.month_categories.find_by(month: month.beginning_of_month)
    { "snooze" => { "month" => month.beginning_of_month.iso8601, "cat" => { category.id.to_s => { "snoozed" => entry&.snoozed? || false } } } }
  end

  def target_image(category)
    category.reload
    { "cat" => { category.id.to_s => category.attributes.slice(*TARGET_FIELDS).as_json.merge("deleted" => category.deleted) } }
  end

  # The plan's Expected Income (#413). A step holds no rows, so the empty
  # "tx" and "sub" keep it the shape of the others.
  def expected_income_image(value)
    { "tx" => {}, "sub" => {}, "expected_income" => { "value" => value } }
  end

  # Rows that did not exist when `before` was taken. A transaction is never
  # hard-deleted, so its before image is its after image marked deleted: the
  # redo stale check then compares every field, not just "still deleted".
  # New lines on an existing live parent follow that rule too. Undo of a
  # whole creation still removes its newly created lines in storage.
  def blank_new_rows(before, after)
    after["tx"].each { |id, attrs| before["tx"][id] = attrs&.merge("deleted" => true) unless before["tx"].key?(id) }
    after["sub"].each do |id, attrs|
      next if before["sub"].key?(id)

      old_parent = attrs && before["tx"][attrs["transaction_id"].to_s]
      before["sub"][id] = old_parent && !old_parent["deleted"] ? attrs.merge("deleted" => true) : nil
    end
    before
  end
end
