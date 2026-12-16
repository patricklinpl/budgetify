# Historical card balances distinguish cash held on a positive card from
# new borrowing. YNAB docs: Credit Cards with a Positive Balance and
# Credit Card Cash Advances. Starting balance is the stored account
# balance less its live transaction total; transaction edits therefore
# recalculate classification rather than freezing the original effects.
#
# An account's rows are walked by date, created_at, id. CreditCardFunding
# orders same-date rows by public id instead, to decide which card a
# category funds first (#404). That order is not used here: a running
# balance per account is a different question, and nothing was recorded
# about it [engineering].
#
# An instance is for one read: it memoizes the rows and their split lines,
# so build a new one after any transaction or split changes.
class CreditCardLedger
  def initialize(budget)
    @budget = budget
  end

  # What a card row moves between its category and the payment category:
  # its debt part (#entries). Negative for new borrowing, positive for a
  # refund or inflow that pays debt off.
  def credit_amount(transaction)
    entries.dig(transaction.id, :debt).to_i
  end

  # The same for one line of a split.
  def sub_credit_amount(sub)
    entries.dig(sub.transaction_id, :lines, sub)&.debt.to_i
  end

  def category_credit_activity(category_id, month)
    category_credit_activity_for_month([ category_id ], month)[category_id]
  end

  # Read-only bulk lookup for the plan header; the single-category lookup
  # reads through it.
  def category_credit_activity_for_month(category_ids, month)
    ids = category_ids.to_set
    totals = Hash.new(0)
    return totals if ids.empty?

    entries.each_value do |entry|
      next unless entry[:month] == month

      entry[:lines].each do |line, part|
        totals[line.category_id] += part.debt if ids.include?(line.category_id)
      end
    end
    totals
  end

  def debt_inflow_through(month)
    entries.values.select { |entry| entry[:month] <= month }.sum { |entry| entry[:debt_inflow] }
  end

  # The correction Ready to Assign adds to the stored activity of the
  # internal "Inflow: Ready to Assign" category, through the month. A row
  # or split line in that category on an on-budget card is money to assign
  # only for its cash part; the rest pays down debt
  # [reference: accounts/change_balance/line_of_credit_to_zero.json]. The
  # part past zero, and the same rule for negative rows, are [inferred].
  # Derived on read, so an earlier-dated row added later reclassifies these.
  def internal_inflow_adjustment_through(month)
    transactions.sum do |transaction|
      entry = entries.fetch(transaction.id)
      next 0 unless entry[:month] <= month && transaction.account.on_budget?

      entry[:lines].sum do |line, part|
        next 0 unless internal_category_ids.include?(line.category_id)

        part.cash - line.amount.to_i
      end
    end
  end

  private
    # A line's change to the account balance, divided at zero: the part
    # below it is debt and the part above it is cash. Both are signed, and
    # they add up to the line's amount. Dividing a row at zero is
    # [reference: fixtures/undocumented/month_rollover/preview/positive_card_balance.json]:
    # a +70.00 payment on a card at -20.00 has cash_amount 50000 and
    # credit_amount 20000. A row with a category that crosses zero is
    # [inferred].
    #
    # The exception is a transfer between a card and a cash account. The
    # transfer itself already counts its cash part (debt_inflow, from the
    # undivided parts), so a category on the row or on its lines moves its
    # full amount to or from the payment category: all debt, no cash
    # [inferred]. Dividing it again would count the cash part twice.
    Parts = Struct.new(:debt, :cash) do
      def self.between(before, after)
        new([ after, 0 ].min - [ before, 0 ].min, [ after, 0 ].max - [ before, 0 ].max)
      end
    end

    # The single walk over each card's rows. A row is one line, or the live
    # lines of its split in creation order, each starting from the balance
    # the line before it left [engineering]. Funding and Ready to Assign
    # both read the parts stored here.
    def entries
      @entries ||= begin
        result = {}
        transactions.group_by(&:account_id).each do |account_id, rows|
          account = rows.first.account
          balance = account.balance.to_i - rows.sum(&:amount)
          rows.sort_by { |t| [ t.date, t.created_at, t.id ] }.each do |transaction|
            before = balance
            balance += transaction.amount.to_i
            whole = Parts.between(before, balance)
            cash_transfer = transaction.transfer_account && cash_account_ids.include?(transaction.transfer_account_id)
            inflow = 0
            if cash_transfer
              inflow = transaction.amount.negative? ? -whole.debt : whole.cash
            end
            result[transaction.id] = {
              month: transaction.month, debt_inflow: inflow,
              debt: cash_transfer ? transaction.amount.to_i : whole.debt,
              lines: line_parts(transaction, before, cash_transfer)
            }
          end
        end
        result
      end
    end

    def line_parts(transaction, before, cash_transfer)
      lines = transaction.sub_transactions.reject(&:deleted?).sort_by { |line| [ line.created_at, line.id ] }
      lines = [ transaction ] if lines.empty?
      balance = before
      lines.to_h do |line|
        previous = balance
        balance += line.amount.to_i
        [ line, cash_transfer ? Parts.new(line.amount.to_i, 0) : Parts.between(previous, balance) ]
      end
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
