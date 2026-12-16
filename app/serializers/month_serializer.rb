# Serializes plan months (spec: MonthSummary / MonthDetail schemas).
# Month rollups are computed from the plan's per-month category amounts
# (month_categories, the categories issue's storage decision):
# income is the month's activity on the internal "Inflow: Ready to
# Assign" category, budgeted the month's assigned total, activity the
# month's total excluding Ready-to-Assign inflows, and to_be_budgeted
# the cumulative Ready to Assign (income minus budgeted through the
# month, spec: MonthSummary.to_be_budgeted). age_of_money stays null
# until that metric is implemented (spec: nullable); months are never
# deleted here, so deleted is always false (spec: MonthSummary.deleted).
class MonthSerializer
  def self.summary_as_json(budget, month)
    new(budget, month).as_json
  end

  # MonthDetail = MonthSummary + categories: every category with amounts
  # specific to the requested month (spec: MonthDetail.categories).
  def self.detail_as_json(budget, month)
    new(budget, month).as_json.merge(
      categories: budget.categories.not_deleted.includes(:category_group, :month_categories).map { |category| CategorySerializer.as_json(category, month: month) }
    )
  end

  def initialize(budget, month)
    @budget = budget
    @month = month
  end

  def as_json
    currency_format = @budget.currency_format
    {
      month: @month.iso8601,
      note: nil,
      **Milliunits.fields(:income, income, currency_format),
      **Milliunits.fields(:budgeted, budgeted, currency_format),
      **Milliunits.fields(:activity, activity, currency_format),
      **Milliunits.fields(:to_be_budgeted, to_be_budgeted, currency_format),
      age_of_money: nil,
      deleted: false
    }
  end

  private
    def month_categories
      MonthCategory.joins(:category).where(categories: { budget_id: @budget.id })
    end

    # Inflows are recorded as activity on the internal "Inflow: Ready to
    # Assign" category (spec: MonthSummary.income). This stays the full
    # amount, card rows included: the spec defines income as the total of
    # transactions categorized to it. Only #to_be_budgeted counts a card
    # row for just the part above a zero balance.
    def income
      month_categories.where(categories: { internal: true }, month: @month).sum(:activity)
    end

    def budgeted
      month_categories.where(categories: { internal: false }, month: @month).sum(:budgeted)
    end

    # Activity excludes transactions categorized to "Inflow: Ready to
    # Assign" (spec: MonthSummary.activity). Credit Card Payment category
    # movements are excluded too: no transactions are categorized to them
    # (spec: SaveTransaction.category_id), so they are not "transactions
    # categorized" in the month.
    def activity
      month_categories.where(categories: { internal: false }, month: @month).sum(:activity)
    end

    # Ready to Assign is cumulative: income minus budgeted through the
    # month. The cash part of a month's category shortfall is deducted
    # from the FOLLOWING month's Ready to Assign (the category stays
    # negative in its overspent month and restarts at zero); the credit
    # part does not reduce Ready to Assign - it becomes credit-card
    # payment underfunding. The shortfall is credit first, up to the
    # category's net card spending (MonthCategory.overspend_split;
    # YNAB docs: cash vs credit overspending; spec:
    # MonthSummary.to_be_budgeted). Uncategorized cash spending is also
    # deducted from the following month (#uncategorized_cash_overspending).
    def to_be_budgeted
      # Transfers from credit (debt) accounts into cash accounts bring new
      # money into the plan, increasing Ready to Assign (YNAB's "Inflow
      # from Debt Account"; docs: Credit Card Cash Advances: An Overview).
      # Cumulative through the month like the rest of the walk. Card
      # payments (cash -> credit) move existing money only. A balance
      # transfer (credit -> credit) counts only the cash it creates from
      # new debt, on a card that ends above zero (#435).
      # Card rows in Ready to Assign that only pay down debt are stored as
      # activity in full but are not money to assign (#399).
      total = debt_inflow_through(@month) + ledger.internal_inflow_adjustment_through(@month) - uncategorized_cash_overspending
      walk_entries_by_category.each_value do |entries|
        balance = 0
        entries.each do |entry|
          if entry.internal
            total += entry.activity
            next
          end

          balance += entry.budgeted + entry.activity
          total -= entry.budgeted
          next if entry.month >= @month
          next unless balance.negative?

          cash, _credit = MonthCategory.overspend_split(balance, entry.credit_activity)
          total -= cash
          balance = 0
        end
      end
      total
    end

    # Cash spent without a category is overspending for its month and is
    # taken from the next month's Ready to Assign: for every month before
    # @month, max(0, -net), where net sums that month's uncategorized rows
    # on on-budget, non-credit accounts [reference: loans/payoff/
    # transfer_full_balance.json, loans/payment/escrow_payment.json,
    # register/file_import/{csv,qfx}_import.json]. Uncategorized card rows
    # are left out [inferred]. A month whose uncategorized net is an inflow
    # changes nothing, and does not offset another month [engineering].
    def uncategorized_cash_overspending
      cash_accounts = @budget.accounts.not_deleted.where(on_budget: true).where.not(type: Account::CREDIT_TYPES).select(:id)
      off_budget = @budget.accounts.where(on_budget: false).select(:id)
      month_key = Arel.sql("strftime('%Y-%m', transactions.date)")
      rows = Transaction.not_deleted
        .where(budget_id: @budget.id, account_id: cash_accounts, opening_balance: false)
        .where(date: ...@month)

      # A split counts through its uncategorized lines only, never through
      # its parent as well. A transfer counts only when it leaves the budget,
      # and so do the lines of a split that is itself a transfer: between
      # on-budget accounts they never have a category (#437).
      whole = rows.where(category_id: nil)
        .where(transfer_account_id: nil).or(rows.where(category_id: nil, transfer_account_id: off_budget))
        .where.not(id: SubTransaction.where(deleted: false, transaction_id: rows.select(:id)).select(:transaction_id))
        .group(month_key).sum(:amount)
      lines = SubTransaction.where(deleted: false, category_id: nil)
        .where(transfer_account_id: nil).or(SubTransaction.where(deleted: false, category_id: nil, transfer_account_id: off_budget))
        .joins(:parent_transaction).merge(rows.where(transfer_account_id: nil).or(rows.where(transfer_account_id: off_budget)))
        .group(month_key).sum("sub_transactions.amount")

      whole.merge(lines) { |_month, a, b| a + b }.values.sum { |net| [ -net, 0 ].max }
    end

    # Normalized month rows for the Ready-to-Assign walk: stored month
    # rows plus synthesized rows for Credit Card Payment categories,
    # whose activity is derived (CreditCardFunding). A red payment
    # category is cash overspending (YNAB docs: When Your Credit Card
    # Payment Category is Red), so synthesized rows are all-cash.
    MonthWalkEntry = Struct.new(:month, :budgeted, :activity, :credit_activity, :internal)

    def walk_entries_by_category
      stored = month_categories.includes(:category).where("month <= ?", @month).order(:month).group_by(&:category_id)
      entries_by_category = stored.transform_values do |entries|
        entries.map { |entry| MonthWalkEntry.new(entry.month, entry.budgeted.to_i, entry.activity.to_i, ledger.category_credit_activity(entry.category_id, entry.month), entry.category.internal?) }
      end

      @budget.categories.not_deleted.where.not(payment_account_id: nil).each do |category|
        stored_budgeted = (entries_by_category.delete(category.id) || []).to_h { |entry| [ entry.month, entry.budgeted ] }
        months = (stored_budgeted.keys + funding.active_months(category.payment_account_id, upto: @month)).uniq.sort
        entries_by_category[category.id] = months.map do |entry_month|
          MonthWalkEntry.new(entry_month, stored_budgeted.fetch(entry_month, 0), funding.payment_activity(category.payment_account_id, entry_month), 0, false)
        end
      end
      entries_by_category
    end

    def funding
      @funding ||= CreditCardFunding.new(@budget)
    end

    # Cumulative milliunits of money the plan's transfers created from new
    # debt through the month: advances into cash accounts, and card-to-card
    # transfers that leave the receiving card above zero. Each transfer pair
    # is counted once (CreditCardLedger).
    def debt_inflow_through(month)
      ledger.debt_inflow_through(month)
    end

    def ledger
      @ledger ||= CreditCardLedger.new(@budget)
    end
end
