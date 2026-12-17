# What must hold after every write, whichever path made it (#456, #457): the
# figures stored on accounts and categories are the sums of the live rows and
# lines, and no live split has lines that do not add up to the row.
module LedgerInvariants
  # An account's balance is the sum of its live rows, split between cleared
  # and uncleared by the row's state.
  def assert_account_balances(plan, label = nil)
    plan.accounts.reload.each do |account|
      rows = account.transactions.not_deleted
      assert_equal rows.sum(:amount), account.balance, "#{label}: #{account.name} balance is not the sum of its rows"
      assert_equal rows.where(cleared: "uncleared").sum(:amount), account.uncleared_balance, "#{label}: #{account.name} uncleared balance"
      assert_equal rows.where.not(cleared: "uncleared").sum(:amount), account.cleared_balance, "#{label}: #{account.name} cleared balance"
    end
  end

  # Every category's activity (and credit activity) in every month equals a
  # fresh sum of the live rows that carry the category and have no lines, and
  # of the live lines of live rows.
  def assert_category_activity(plan, label = nil)
    fresh = Hash.new(0)
    credit = Hash.new(0)
    plan.transactions.not_deleted.includes(:account, :sub_transactions).each do |row|
      lines = row.sub_transactions.reject(&:deleted)
      parts = lines.empty? ? [ [ row.category_id, row.amount ] ] : lines.map { |line| [ line.category_id, line.amount ] }
      parts.each do |category_id, amount|
        next if category_id.nil?

        fresh[[ category_id, row.date.beginning_of_month ]] += amount.to_i
        credit[[ category_id, row.date.beginning_of_month ]] += amount.to_i if row.account.credit?
      end
    end
    stored = MonthCategory.where(category_id: plan.categories.select(:id)).to_h { |entry| [ [ entry.category_id, entry.month ], entry ] }
    (fresh.keys | stored.keys).each do |key|
      entry = stored[key]
      assert_equal fresh[key], entry&.activity.to_i, "#{label}: category #{key.first} activity in #{key.last}"
      assert_equal credit[key], entry&.credit_activity.to_i, "#{label}: category #{key.first} credit activity in #{key.last}"
    end
  end

  # No live split has lines that differ from its amount, but the rows in
  # `except` (public ids), which started that way.
  def assert_splits_add_up(plan, except: [], label: nil)
    off = Transaction.where(budget_id: plan.id).unbalanced_splits.map(&:public_id) - except
    assert_empty off, "#{label}: splits whose lines do not add up"
  end

  def assert_ledger_consistent(plan, except: [], label: nil)
    assert_account_balances(plan, label)
    assert_category_activity(plan, label)
    assert_splits_add_up(plan, except: except, label: label)
  end
end
