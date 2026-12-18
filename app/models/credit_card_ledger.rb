# Historical card balances distinguish cash held on a positive card from
# new borrowing. YNAB docs: Credit Cards with a Positive Balance and
# Credit Card Cash Advances. Starting balance is the stored account
# balance less its live transaction total; transaction edits therefore
# recalculate classification rather than freezing the original effects.
#
# An account's rows are walked by date, then outflows before inflows, then
# public id, so the order in which same-date rows were entered does not
# change the plan (#440). On a card at 0.00, a purchase and an equal refund
# on one date are both fully debt [reference:
# fixtures/undocumented/month_rollover/before_boundary/december.json]; the
# refund has the lower id there (in the original recording; the committed file
# has replaced ids, #440), so lowest id first is ruled out. Outflows
# first fits that pair and so does entry order: choosing outflows first, and
# public id as the last tie-break, is [engineering]. A starting balance is
# what the card held before its other rows, so it leads its date
# [engineering]. The lines of a split keep their own order (created_at, id).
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
  # reads through it. The month's totals are summed once for every category
  # and kept for the instance, so a list of categories and months reads the
  # rows once.
  def category_credit_activity_for_month(category_ids, month)
    ids = category_ids.to_set
    totals = Hash.new(0)
    return totals if ids.empty?

    month_totals = credit_activity_by_month.fetch(month, {})
    ids.each { |id| totals[id] = month_totals[id] if month_totals.key?(id) }
    totals
  end

  def debt_inflow_through(month)
    through(debt_inflow_by_month, month)
  end

  # Cash that transfers from other cards used to pay off each card's debt in
  # the month, by receiving account. It leaves the receiving card's payment
  # category, as a payment from checking does (#435).
  def card_transfer_payments(month)
    totals = Hash.new(0)
    card_payments_by_month.fetch(month, {}).each { |account_id, cash| totals[account_id] += cash }
    totals
  end

  # The correction Ready to Assign adds to the stored activity of the
  # internal "Inflow: Ready to Assign" category, through the month. A row
  # or split line in that category on an on-budget card is money to assign
  # only for its cash part; the rest pays down debt
  # [reference: accounts/change_balance/line_of_credit_to_zero.json]. The
  # part past zero, and the same rule for negative rows, are [inferred].
  # Derived on read, so an earlier-dated row added later reclassifies these.
  def internal_inflow_adjustment_through(month)
    through(internal_adjustment_by_month, month)
  end

  # [engineering, #458] A marked, uncategorized negative opening can use
  # positive card cash left by earlier activity. Only that cash leaves the
  # plan, in the opening month; new debt does not. This is not category activity.
  def opening_balance_cash_adjustment_through(month)
    through(opening_cash_by_month, month)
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
          rows.sort_by { |t| walk_order(t) }.each do |transaction|
            before = balance
            balance += transaction.amount.to_i
            whole = Parts.between(before, balance)
            cash_transfer = transaction.transfer_account && cash_account_ids.include?(transaction.transfer_account_id)
            inflow = 0
            if cash_transfer
              inflow = transaction.amount.negative? ? -whole.debt : whole.cash
            end
            result[transaction.id] = {
              month: transaction.month, account_id: account_id, debt_inflow: inflow,
              debt: cash_transfer ? transaction.amount.to_i : whole.debt,
              lines: line_parts(transaction, before, cash_transfer)
            }
          end
        end
        count_card_transfers(result)
        result
      end
    end

    # The sums below are taken per month once and added up through a month,
    # so that a list of months does not walk every row again for each one.
    def credit_activity_by_month
      @credit_activity_by_month ||= begin
        result = {}
        entries.each_value do |entry|
          month_totals = (result[entry[:month]] ||= Hash.new(0))
          entry[:lines].each { |line, part| month_totals[line.category_id] += part.debt }
        end
        result
      end
    end

    def debt_inflow_by_month
      @debt_inflow_by_month ||= entries.values.each_with_object(Hash.new(0)) { |entry, result| result[entry[:month]] += entry[:debt_inflow] }
    end

    def card_payments_by_month
      @card_payments_by_month ||= begin
        result = {}
        entries.each_value do |entry|
          next unless entry[:card_payment]

          month_totals = (result[entry[:month]] ||= Hash.new(0))
          month_totals[entry[:account_id]] += entry[:card_payment]
        end
        result
      end
    end

    def internal_adjustment_by_month
      @internal_adjustment_by_month ||= transactions.each_with_object(Hash.new(0)) do |transaction, result|
        entry = entries.fetch(transaction.id)
        next unless transaction.account.on_budget?

        entry[:lines].each do |line, part|
          result[entry[:month]] += part.cash - line.amount.to_i if internal_category_ids.include?(line.category_id)
        end
      end
    end

    def opening_cash_by_month
      @opening_cash_by_month ||= transactions.each_with_object(Hash.new(0)) do |row, result|
        next unless row.opening_balance? && row.category_id.nil? && row.transfer_account_id.nil? && row.amount.negative? && row.account.on_budget?

        entry = entries.fetch(row.id)
        # Only an ordinary opening row, not lines of a split.
        part = entry[:lines][row]
        result[entry[:month]] += part.cash if part && !part.cash.zero?
      end
    end

    def through(by_month, month)
      by_month.sum { |entry_month, amount| entry_month <= month ? amount : 0 }
    end

    def walk_order(transaction)
      [ transaction.date, transaction.opening_balance? ? 0 : 1, transaction.amount.to_i.positive? ? 1 : 0, transaction.public_id ]
    end

    # A transfer between two cards is a pair of rows, each already divided in
    # its own walk. Their cash parts add up to the cash the pair uses or
    # creates (#435): 0 when only debt or only cash moves. Cash used to pay
    # debt leaves the receiving card's payment category, and cash created
    # from new debt is money to assign, as with a cash advance; which of the
    # two changes is [inferred]. Each pair is counted once, from its
    # receiving row, and only while both rows are live.
    #
    # A line with a category counts its own cash part in that category, so
    # it is left out. Only rows saved before #437 have one.
    def count_card_transfers(result)
      by_id = transactions.index_by(&:id)
      transactions.each do |transaction|
        partner = by_id[transaction.transfer_transaction_id]
        next unless partner && transaction.amount.to_i.positive?

        entry = result.fetch(transaction.id)
        cash = uncategorized_cash(entry) + uncategorized_cash(result.fetch(partner.id))
        if cash.positive?
          entry[:debt_inflow] += cash
        elsif cash.negative?
          entry[:card_payment] = -cash
        end
      end
    end

    def uncategorized_cash(entry)
      entry[:lines].sum { |line, part| line.category_id ? 0 : part.cash }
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
