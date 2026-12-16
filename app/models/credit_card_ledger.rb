# Historical card balances distinguish cash held on a positive card from
# new borrowing. YNAB docs: Credit Cards with a Positive Balance and
# Credit Card Cash Advances. Starting balance is the stored account
# balance less its live transaction total; transaction edits therefore
# recalculate classification rather than freezing the original effects.
#
# An instance is for one read: it memoizes the rows and their split lines,
# so build a new one after any transaction or split changes.
class CreditCardLedger
  def initialize(budget)
    @budget = budget
  end

  def credit_amount(transaction, amount = transaction.amount)
    amount = amount.to_i
    return amount if amount >= 0

    -entries.fetch(transaction.id, {}).fetch(:new_debt, -amount)
  end

  def sub_credit_amount(sub, parts: nil)
    return sub.amount if sub.amount >= 0

    entry = entries[sub.transaction_id]
    return 0 unless entry

    parts ||= sub.parent_transaction.sub_transactions.not_deleted.order(:created_at, :id)
    # Each line's own new debt, not the parent's net: a later inflow line
    # in the same split must not cancel the debt an earlier purchase made.
    remaining = walk_lines(parts, entry[:before]).sum do |_part, previous, balance|
      new_debt_between(previous, balance)
    end
    parts.each do |part|
      next unless part.amount.negative?
      portion = [ -part.amount, remaining ].min
      return -portion if part.id == sub.id
      remaining -= portion
    end
    0
  end

  def category_credit_activity(category_id, month)
    total = 0
    transactions.each do |transaction|
      next unless transaction.month == month
      parts = transaction.sub_transactions.reject(&:deleted?).sort_by { |part| [ part.created_at, part.id ] }
      if parts.any?
        parts.each do |sub|
          total += sub_credit_amount(sub, parts: parts) if sub.category_id == category_id
        end
      elsif transaction.category_id == category_id
        total += credit_amount(transaction)
      end
    end
    total
  end

  # Read-only bulk lookup for the plan header. Use the same ledger amounts
  # and split order as the single-category lookup, but use the associations
  # already preloaded by #transactions instead of re-querying each split.
  def category_credit_activity_for_month(category_ids, month)
    ids = category_ids.to_set
    totals = Hash.new(0)
    return totals if ids.empty?

    transactions.each do |transaction|
      next unless transaction.month == month

      parts = transaction.sub_transactions.reject(&:deleted?).sort_by { |part| [ part.created_at, part.id ] }
      if parts.empty?
        totals[transaction.category_id] += credit_amount(transaction) if ids.include?(transaction.category_id)
      else
        parts.each do |part|
          totals[part.category_id] += sub_credit_amount(part, parts: parts) if ids.include?(part.category_id)
        end
      end
    end
    totals
  end

  def debt_inflow_through(month)
    entries.values.select { |entry| entry[:month] <= month }.sum { |entry| entry[:debt_inflow] }
  end

  # The correction Ready to Assign adds to the stored activity of the
  # internal "Inflow: Ready to Assign" category, through the month. A row
  # in that category on an on-budget card is money to assign only for the
  # part that takes the balance above zero; the rest pays down debt
  # [reference: accounts/change_balance/line_of_credit_to_zero.json]. The
  # part past zero, and the same rule for negative rows, are [inferred].
  # Split lines are walked in the order #sub_credit_amount uses, each from
  # the balance the line before it left [engineering]. Derived on read, so
  # an earlier-dated row added later reclassifies these.
  def internal_inflow_adjustment_through(month)
    transactions.sum do |transaction|
      entry = entries.fetch(transaction.id)
      next 0 unless entry[:month] <= month && transaction.account.on_budget?

      income_adjustment(transaction, entry[:before])
    end
  end

  private
    def entries
      @entries ||= begin
        result = {}
        transactions.group_by(&:account_id).each do |account_id, rows|
          account = rows.first.account
          balance = account.balance.to_i - rows.sum(&:amount)
          rows.sort_by { |t| [ t.date, t.created_at, t.id ] }.each do |transaction|
            before = balance
            balance += transaction.amount.to_i
            new_debt = new_debt_between(before, balance)
            inflow = 0
            if transaction.transfer_account && cash_account_ids.include?(transaction.transfer_account_id)
              if transaction.amount.negative?
                inflow = new_debt
              else
                inflow = [ balance, 0 ].max - [ before, 0 ].max
              end
            end
            result[transaction.id] = { before: before, new_debt: new_debt, debt_inflow: inflow, month: transaction.month }
          end
        end
        result
      end
    end

    def income_adjustment(transaction, before)
      parts = transaction.sub_transactions.reject(&:deleted?).sort_by { |part| [ part.created_at, part.id ] }
      parts = [ transaction ] if parts.empty?
      walk_lines(parts, before).sum do |part, previous, balance|
        next 0 unless internal_category_ids.include?(part.category_id)
        # A transfer with a cash account already counts through debt_inflow.
        next -part.amount.to_i if cash_account_ids.include?(transaction.transfer_account_id)

        [ balance, 0 ].max - [ previous, 0 ].max - part.amount.to_i
      end
    end

    # [part, balance before it, balance after it] for each line in order.
    # Funding and the Ready to Assign rule both read split lines through
    # this, so they cannot disagree about a line.
    def walk_lines(parts, before)
      balance = before
      parts.map do |part|
        previous = balance
        balance += part.amount.to_i
        [ part, previous, balance ]
      end
    end

    def new_debt_between(before, after)
      [ [ -after, 0 ].max - [ -before, 0 ].max, 0 ].max
    end

    def internal_category_ids
      @internal_category_ids ||= @budget.categories.where(internal: true).pluck(:id).to_set
    end

    def transactions
      @transactions ||= Transaction.not_deleted.where(budget_id: @budget.id, account_id: credit_account_ids)
        .includes(:account, :transfer_account, :sub_transactions).to_a
    end

    def credit_account_ids
      @credit_account_ids ||= @budget.accounts.not_deleted.where(type: Account::CREDIT_TYPES).pluck(:id)
    end

    def cash_account_ids
      @cash_account_ids ||= @budget.accounts.not_deleted.where(type: %w[checking savings cash], on_budget: true).pluck(:id)
    end
end
