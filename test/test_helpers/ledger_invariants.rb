# What must hold after every write, whichever path made it (#456, #457): the
# figures stored on accounts and categories are the sums of the live rows and
# lines, and no live split has lines that do not add up to the row. Reads a
# plan in a handful of queries, so a generator can call it after every step.
module LedgerInvariants
  # An account's balance is the sum of its live rows, split between cleared
  # and uncleared by the row's state.
  def assert_account_balances(plan, label = nil)
    sums = plan.transactions.not_deleted.group(:account_id, :cleared).sum(:amount)
    plan.accounts.reload.each do |account|
      uncleared = sums.sum { |(id, cleared), amount| id == account.id && cleared == "uncleared" ? amount : 0 }
      total = sums.sum { |(id, _), amount| id == account.id ? amount : 0 }
      assert_equal total, account.balance, "#{label}: #{account.name} balance is not the sum of its rows"
      assert_equal uncleared, account.uncleared_balance, "#{label}: #{account.name} uncleared balance"
      assert_equal total - uncleared, account.cleared_balance, "#{label}: #{account.name} cleared balance"
    end
  end

  # Every category's activity (and credit activity) in every month equals a
  # fresh sum of the live rows that carry the category and have no lines, and
  # of the live lines of live rows.
  def assert_category_activity(plan, label = nil)
    credit_accounts = plan.accounts.select(&:credit?).map(&:id)
    rows = plan.transactions.not_deleted.pluck(:id, :account_id, :date, :amount, :category_id)
    lines = SubTransaction.not_deleted.where(transaction_id: plan.transactions.not_deleted.select(:id)).pluck(:transaction_id, :amount, :category_id).group_by(&:first)
    fresh = Hash.new(0)
    credit = Hash.new(0)
    rows.each do |id, account_id, date, amount, category_id|
      parts = lines.key?(id) ? lines[id].map { |_, line_amount, line_category| [ line_category, line_amount ] } : [ [ category_id, amount ] ]
      parts.each do |part_category, part_amount|
        next if part_category.nil?

        key = [ part_category, date.beginning_of_month ]
        fresh[key] += part_amount.to_i
        credit[key] += part_amount.to_i if credit_accounts.include?(account_id)
      end
    end
    stored = MonthCategory.where(category_id: plan.categories.select(:id)).pluck(:category_id, :month, :activity, :credit_activity).to_h { |c, m, a, k| [ [ c, m ], [ a.to_i, k.to_i ] ] }
    (fresh.keys | stored.keys).each do |key|
      assert_equal [ fresh[key], credit[key] ], stored.fetch(key, [ 0, 0 ]), "#{label}: category #{key.first} activity and credit activity in #{key.last}"
    end
  end

  # No live split has lines that differ from its amount, but the rows in
  # `except` (public ids), which started that way.
  def assert_splits_add_up(plan, except: [], label: nil)
    off = plan.transactions.unbalanced_splits.map(&:public_id) - except
    assert_empty off, "#{label}: splits whose lines do not add up"
  end

  # Every stored row, line and figure an Undo step guards or restores: what
  # Undo and Redo must give back exactly: the live rows and lines and the
  # figures. A month without activity is not a figure, and a row an Undo
  # removed stays as a deleted one.
  def ledger_figures(plan)
    [ plan.accounts.reload.order(:id).pluck(:id, :balance, :cleared_balance, :uncleared_balance),
      MonthCategory.where(category_id: plan.categories.select(:id)).where("activity <> 0 OR credit_activity <> 0").order(:category_id, :month).pluck(:category_id, :month, :activity, :credit_activity),
      plan.transactions.not_deleted.order(:id).pluck(:id, *UndoSnapshot::TX_FIELDS),
      SubTransaction.not_deleted.where(transaction_id: plan.transactions.not_deleted.select(:id)).order(:id).pluck(:id, *UndoSnapshot::SUB_FIELDS) ]
  end

  # The parts of two figure sets that differ, short enough to read.
  def figures_difference(expected, actual)
    expected.zip(actual).each_with_index.filter_map do |(want, got), index|
      "part #{index}: only expected #{(want - got).first(4).inspect}, only actual #{(got - want).first(4).inspect}" if want != got
    end.join("; ")
  end

  def assert_same_figures(expected, actual, message)
    assert expected == actual, "#{message}: #{figures_difference(expected, actual)}"
  end

  # Ready to Assign plus every category's available, payment categories
  # included, is the cash and the card balances above zero that the budget
  # holds (as in CardTransferRules).
  def assert_money_kept(plan, month: Date.current.beginning_of_month, label: nil)
    detail = MonthSerializer.detail_as_json(plan.reload, month)
    internal = plan.categories.where(internal: true).pluck(:public_id)
    total = detail[:to_be_budgeted] + detail[:categories].reject { |category| internal.include?(category[:id]) }.sum { |category| category[:balance] }
    exists = plan.accounts.not_deleted.select { |account| account.on_budget? && !account.loan? }.sum { |account| account.credit? ? [ account.balance, 0 ].max : account.balance }
    assert_equal exists, total, "#{label}: Ready to Assign and the categories do not add up to the money"
  end

  def assert_ledger_consistent(plan, except: [], label: nil)
    assert_account_balances(plan, label)
    assert_category_activity(plan, label)
    assert_splits_add_up(plan, except: except, label: label)
  end
end
