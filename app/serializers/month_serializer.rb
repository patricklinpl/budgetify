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
#
# One class computes the figures for any number of months (.summaries): a
# list builds the card ledger, funding, stored month rows, uncategorized cash
# and notes once and walks the months in order, carrying Ready to Assign
# forward. MonthSerializer.new(plan, month).as_json is a list of one.
class MonthSerializer
  def self.summary_as_json(budget, month)
    new(budget, month).as_json
  end

  # The summaries of the given months, in the order given. One read: the
  # ledger, funding and rows are built for this call and not kept.
  def self.summaries(budget, months)
    return [] if months.empty?

    computation = Computation.new(budget, months.max)
    sorted = months.uniq.sort
    figures = sorted.zip(computation.walk(sorted)).to_h
    notes = budget.plan_month_notes.where(month: sorted).pluck(:month, :body).to_h
    currency_format = budget.currency_format
    months.map do |month|
      income, budgeted, activity = computation.totals(month)
      {
        month: month.iso8601,
        note: notes[month].presence,
        **Milliunits.fields(:income, income, currency_format),
        **Milliunits.fields(:budgeted, budgeted, currency_format),
        **Milliunits.fields(:activity, activity, currency_format),
        **Milliunits.fields(:to_be_budgeted, figures.fetch(month), currency_format),
        age_of_money: nil,
        deleted: false
      }
    end
  end

  # MonthDetail = MonthSummary + categories: every category with amounts
  # specific to the requested month (spec: MonthDetail.categories).
  def self.detail_as_json(budget, month)
    funding = CreditCardFunding.new(budget)
    new(budget, month).as_json.merge(
      categories: budget.categories.not_deleted.includes(:category_group, :month_categories).map { |category| CategorySerializer.as_json(category, month: month, funding: funding) }
    )
  end

  def initialize(budget, month)
    @budget = budget
    @month = month
  end

  def as_json
    self.class.summaries(@budget, [ @month ]).first
  end

  private
    # Cash spent without a category before this month, that is taken from its
    # Ready to Assign (Computation#uncategorized_cash_overspending).
    def uncategorized_cash_overspending
      Computation.new(@budget, @month).uncategorized_cash_overspending(@month)
    end

  # The figures of a list of months, read once: the stored month rows, the
  # card ledger and funding, and the uncategorized cash. Create one per read;
  # nothing is kept beyond it.
  class Computation
    def initialize(budget, last_month)
      @budget = budget
      @last_month = last_month
    end

    # [income, budgeted, activity] of the month, from its stored rows.
    #
    # Inflows are recorded as activity on the internal "Inflow: Ready to
    # Assign" category (spec: MonthSummary.income). This stays the full
    # amount, card rows included: the spec defines income as the total of
    # transactions categorized to it. Only to_be_budgeted counts a card
    # row for just the part above a zero balance.
    #
    # Budgeted is the month's assigned total. Activity excludes transactions
    # categorized to "Inflow: Ready to Assign" (spec: MonthSummary.activity).
    # Credit Card Payment category movements are excluded too: no
    # transactions are categorized to them (spec: SaveTransaction.category_id),
    # so they are not "transactions categorized" in the month.
    def totals(month)
      totals_by_month.fetch(month, [ 0, 0, 0 ])
    end

    # Ready to Assign (to_be_budgeted) for each of the months, which must be
    # in ascending order.
    #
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
    # Each category is walked once, and its running total carried to the
    # next month asked for.
    def walk(months)
      walkers = category_walks
      months.map { |month| total_through(walkers, month) }
    end

    # The parts that make up the month's Ready to Assign (the same figure
    # `walk` returns), for ReadyToAssign's breakdown: the previous month's
    # total, the month's inflows and debt-account inflow, the cash overspending
    # of the previous month (categories and uncategorized spending), and the
    # month's assigned total. Always: leftover + inflows + debt_inflow -
    # cash_overspending - assigned == total.
    def parts(month)
      prev = month.prev_month
      walkers = category_walks
      leftover = total_through(walkers, prev)
      total = total_through(walkers, month)
      income, assigned, = totals(month)
      {
        leftover: leftover,
        inflows: income + ledger.internal_inflow_adjustment_through(month) - ledger.internal_inflow_adjustment_through(prev),
        debt_inflow: ledger.debt_inflow_through(month) - ledger.debt_inflow_through(prev),
        cash_overspending: walkers.sum { |walk| walk.shortfall_in(prev) } + uncategorized_cash_overspending(month) - uncategorized_cash_overspending(prev),
        assigned: assigned,
        total: total
      }
    end

    # Cash spent without a category is overspending for its month and is
    # taken from the next month's Ready to Assign: for every month before
    # the one asked for, max(0, -net), where net sums that month's
    # uncategorized rows on on-budget, non-credit accounts [reference:
    # loans/payoff/transfer_full_balance.json, loans/payment/escrow_payment.json,
    # register/file_import/{csv,qfx}_import.json]. Uncategorized card rows
    # are left out [inferred]. A month whose uncategorized net is an inflow
    # changes nothing, and does not offset another month [engineering].
    def uncategorized_cash_overspending(month)
      key = month.strftime("%Y-%m")
      uncategorized_net_by_month.sum { |net_key, net| net_key < key ? [ -net, 0 ].max : 0 }
    end

    private
      # Transfers from credit (debt) accounts into cash accounts bring new
      # money into the plan, increasing Ready to Assign (YNAB's "Inflow
      # from Debt Account"; docs: Credit Card Cash Advances: An Overview).
      # Cumulative through the month like the rest of the walk. Card
      # payments (cash -> credit) move existing money only. A balance
      # transfer (credit -> credit) counts only the cash it creates from
      # new debt, on a card that ends above zero (#435).
      # Card rows in Ready to Assign that only pay down debt are stored as
      # activity in full but are not money to assign (#399).
      def total_through(walkers, month)
        total = ledger.debt_inflow_through(month) + ledger.internal_inflow_adjustment_through(month) - uncategorized_cash_overspending(month)
        walkers.each { |walk| total += walk.through(month) }
        total
      end

      # Normalized month rows for the Ready-to-Assign walk: stored month
      # rows plus synthesized rows for Credit Card Payment categories,
      # whose activity is derived (CreditCardFunding). A red payment
      # category is cash overspending (YNAB docs: When Your Credit Card
      # Payment Category is Red), so synthesized rows are all-cash.
      MonthWalkEntry = Struct.new(:month, :budgeted, :activity, :credit_activity, :internal)

      # One category's entries, walked from the first month to the last
      # month asked for, in ascending order. `through` is the category's
      # part of Ready to Assign through the month: an assigned amount is
      # taken out, an internal category's activity is put in, and the cash
      # part of an earlier month's shortfall is taken out (its balance then
      # restarts at zero).
      class CategoryWalk
        def initialize(entries)
          @entries = entries
          @index = 0
          @balance = 0
          @total = 0
          @shortfalls = Hash.new(0)
        end

        # The cash part of the shortfall the category had in the month, once
        # `through` has been asked for a later month.
        def shortfall_in(month) = @shortfalls[month]

        def through(month)
          while (entry = @entries[@index]) && entry.month < month
            if entry.internal
              @total += entry.activity
            else
              @balance += entry.budgeted + entry.activity
              @total -= entry.budgeted
              if @balance.negative?
                cash, _credit = MonthCategory.overspend_split(@balance, entry.credit_activity)
                @total -= cash
                @shortfalls[entry.month] += cash
                @balance = 0
              end
            end
            @index += 1
          end

          entry = @entries[@index]
          return @total unless entry && entry.month == month

          entry.internal ? @total + entry.activity : @total - entry.budgeted
        end
      end

      def stored_rows
        @stored_rows ||= MonthCategory.joins(:category).where(categories: { budget_id: @budget.id })
          .where("month_categories.month <= ?", @last_month).preload(:category).to_a
      end

      def totals_by_month
        @totals_by_month ||= stored_rows.each_with_object({}) do |row, result|
          sums = (result[row.month] ||= [ 0, 0, 0 ])
          if row.category.internal?
            sums[0] += row.activity.to_i
          else
            sums[1] += row.budgeted.to_i
            sums[2] += row.activity.to_i
          end
        end
      end

      def category_walks
        stored = stored_rows.sort_by(&:month).group_by(&:category_id)
        entries_by_category = stored.transform_values do |entries|
          entries.map { |entry| MonthWalkEntry.new(entry.month, entry.budgeted.to_i, entry.activity.to_i, ledger.category_credit_activity(entry.category_id, entry.month), entry.category.internal?) }
        end

        @budget.categories.not_deleted.where.not(payment_account_id: nil).each do |category|
          stored_budgeted = (entries_by_category.delete(category.id) || []).to_h { |entry| [ entry.month, entry.budgeted ] }
          months = (stored_budgeted.keys + funding.active_months(category.payment_account_id, upto: @last_month)).uniq.sort
          entries_by_category[category.id] = months.map do |entry_month|
            MonthWalkEntry.new(entry_month, stored_budgeted.fetch(entry_month, 0), funding.payment_activity(category.payment_account_id, entry_month), 0, false)
          end
        end
        entries_by_category.values.map { |entries| CategoryWalk.new(entries) }
      end

      # The net of each calendar month's uncategorized cash rows, by "YYYY-MM".
      def uncategorized_net_by_month
        @uncategorized_net_by_month ||= begin
          cash_accounts = @budget.accounts.not_deleted.where(on_budget: true).where.not(type: Account::CREDIT_TYPES).select(:id)
          off_budget = @budget.accounts.where(on_budget: false).select(:id)
          month_key = Arel.sql("strftime('%Y-%m', transactions.date)")
          rows = Transaction.not_deleted
            .where(budget_id: @budget.id, account_id: cash_accounts, opening_balance: false)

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

          whole.merge(lines) { |_month, a, b| a + b }
        end
      end

      def funding
        @funding ||= CreditCardFunding.new(@budget)
      end

      def ledger
        @ledger ||= CreditCardLedger.new(@budget)
      end
  end
end
