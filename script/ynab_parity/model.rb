# Reference model of YNAB's plan arithmetic (#418). Plain Ruby: it does not load
# Rails or any Budgetify code, so it can disagree with the app.
#
# [reference] It was checked against the activity, available and Ready to Assign
# values YNAB calculated in the December 2026 recording: 344 plan states, 20,196
# values, no mismatches. That recording is private; test/parity/ynab_parity_model_test.rb checks the model
# against the fixtures that are committed.
#
# Amounts are integer milliunits and months are "YYYY-MM" strings. Split lines
# are passed as separate rows. Ready to Assign is the value before money
# assigned in later months is subtracted (YNAB's available_to_budget).
module YnabParity
  # kind: :cash, :card or :off_budget
  Account = Struct.new(:id, :kind)
  # account and transfer_to are Account ids; category is a category id, :income
  # for "Inflow: Ready to Assign", or nil for an uncategorized row.
  Row = Struct.new(:account, :category, :date, :amount, :transfer_to)
  # assigned maps [category, month] to an amount. Rows on the same date count in
  # the order given.
  Plan = Struct.new(:accounts, :categories, :assigned, :rows)

  class Model
    # Categories map to { activity:, available: }, cards to { available: } of
    # their Credit Card Payment category.
    Result = Struct.new(:ready_to_assign, :categories, :payments)

    def initialize(plan, months)
      @plan = plan
      @months = months
      @kinds = plan.accounts.to_h { |account| [ account.id, account.kind ] }
    end

    def results
      collect
      ready = 0
      owed = 0
      @months.to_h do |month|
        ready += @income[month] - owed - assigned_in(month)
        # A net uncategorized inflow adds nothing to the next month [engineering, unverified].
        owed = [ -@uncategorized[month], 0 ].max
        funded = Hash.new(0)
        categories = @plan.categories.to_h do |id|
          values, cash_overspent = category_month(id, month, funded)
          owed += cash_overspent
          [ id, values ]
        end
        payments = cards.to_h do |id|
          available = @carried[id] + @plan.assigned.fetch([ id, month ], 0) + funded[id] - @paid[[ id, month ]]
          owed += [ -available, 0 ].max
          @carried[id] = [ available, 0 ].max
          [ id, { available: available } ]
        end
        [ month, Result.new(ready, categories, payments) ]
      end
    end

    private
      def cards
        @kinds.select { |_, kind| kind == :card }.keys
      end

      def assigned_in(month)
        @plan.assigned.sum { |(_, assigned_month), amount| assigned_month == month ? amount : 0 }
      end

      def collect
        @income = Hash.new(0)
        @uncategorized = Hash.new(0)
        @cash = Hash.new(0)
        @paid = Hash.new(0)
        @carried = Hash.new(0)
        @card_rows = Hash.new { |hash, key| hash[key] = [] }
        balances = Hash.new(0)
        @plan.rows.each_with_index.sort_by { |row, index| [ row.date, index ] }.each do |row, _|
          before = balances[row.account]
          balances[row.account] += row.amount
          case @kinds.fetch(row.account)
          when :card then collect_card(row, before, balances[row.account])
          when :cash then collect_cash(row)
          end
        end
      end

      def collect_card(row, before, after)
        month = row.date[0, 7]
        above_zero = [ after, 0 ].max - [ before, 0 ].max
        if row.transfer_to && @kinds.fetch(row.transfer_to) != :off_budget
          return unless @kinds.fetch(row.transfer_to) == :cash && row.amount.positive?

          @paid[[ row.account, month ]] += row.amount
          @income[month] += above_zero
        elsif row.category == :income
          # Only the part that takes the card above zero is money to assign.
          @income[month] += above_zero
        elsif row.category
          @card_rows[[ row.category, month ]] << row
        end
      end

      def collect_cash(row)
        return if row.transfer_to && @kinds.fetch(row.transfer_to) != :off_budget

        month = row.date[0, 7]
        case row.category
        when :income then @income[month] += row.amount
        when nil then @uncategorized[month] += row.amount
        else @cash[[ row.category, month ]] += row.amount
        end
      end

      # A shortfall is credit overspending first, up to the net card spending;
      # the rest is cash overspending, taken from next month's Ready to Assign.
      def category_month(id, month, funded)
        rows = @card_rows[[ id, month ]]
        card_activity = rows.sum(&:amount)
        activity = @cash[[ id, month ]] + card_activity
        available = @carried[id] + @plan.assigned.fetch([ id, month ], 0) + activity
        short = [ -available, 0 ].max
        credit_overspent = [ short, [ -card_activity, 0 ].max ].min
        fund_cards(rows, [ -card_activity - credit_overspent, 0 ].max, funded)
        @carried[id] = [ available, 0 ].max
        [ { activity: activity, available: available }, short - credit_overspent ]
      end

      # Purchases are funded in date order; refunds take money back out.
      def fund_cards(rows, pool, funded)
        pool += rows.sum { |row| [ row.amount, 0 ].max }
        rows.each do |row|
          if row.amount.negative?
            part = [ -row.amount, pool ].min
            funded[row.account] += part
            pool -= part
          else
            funded[row.account] -= row.amount
          end
        end
      end
  end
end
