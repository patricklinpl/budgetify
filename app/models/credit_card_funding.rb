# Computes the derived month amounts of Credit Card Payment categories
# (YNAB docs: "Handling Credit Cards in YNAB: An Overview", "Handling
# Credit Card Overspending: An Overview", "Credit Card Payments: A
# Guide", "When Your Credit Card Payment Category is Red"):
#
# - Funded credit spending moves funds from the spending category into
#   the card's payment category. Ready to Assign is unaffected: the money
#   was already assigned to the spending category. The funded portion of
#   a category's credit spending is what remains once the month's
#   shortfall is attributed credit-first (MonthCategory.overspend_split):
#   the category's money covers cash spending before card spending, so the
#   shortfall is credit overspending up to the month's net card spending.
# - Overspent credit spending does NOT move: it becomes card
#   underfunding (the payment category simply does not receive it).
# - Payments (transfers into the credit account from a cash account, and the
#   cash part of a payment from another card that is above zero, #435) spend
#   the payment category's Available; paying more than Available makes the category
#   red, which is cash overspending handled by the generic month rules.
# - Users may also assign directly to the payment category; those stored
#   budgeted amounts are handled by the generic month-category flow.
#
# Amounts are derived at read time from stored month aggregates and
# transactions. Retroactive edits recalculate the result.
#
# A category's money covers its card purchases earliest date first. Purchases
# on the same date go in order of the transaction's public id, and the lines
# of one split in their own order (created_at, id), so neither the order of
# entry nor an edit decides which card is funded. Entry order is ruled out
# [reference: month_rollover/preview/same_date_multi_card.json and
# same_date_multi_card_reverse_entry.json]; lowest id first fits the recorded
# pairs but is not proven by them [inferred] (#404).
#
# CreditCardLedger walks an account's running balance in its own order: date,
# outflows before inflows, then public id (#440).
class CreditCardFunding
  def initialize(budget)
    @budget = budget
  end

  # Net movement into the card's payment category for the month, in
  # milliunits: funded credit spending in, payments out.
  def payment_activity(account_id, month)
    funded_by_account(month)[account_id].to_i - payments_by_account(month)[account_id].to_i
  end

  # Plan months (first-of-month dates) up to `upto` in which the card has
  # funding or payment activity.
  def active_months(account_id, upto:)
    limit = upto.end_of_month
    activity_dates.fetch(account_id, []).filter_map { |date, active| date.beginning_of_month if active && date <= limit }.uniq
  end

  private
    # One instance is for one read: the rows below are loaded once and kept,
    # so build a new one after any write. Nothing is stored beyond it.
    def funded_by_account(month)
      @funded_by_account ||= {}
      @funded_by_account[month] ||= compute_funded(month)
    end

    def payments_by_account(month)
      @payments_by_account ||= {}
      @payments_by_account[month] ||= cash_payments.fetch(month, {})
        .merge(ledger.card_transfer_payments(month)) { |_account_id, cash, cards| cash + cards }
    end

    # Payments from cash accounts into a card, by month and card.
    def cash_payments
      @cash_payments ||= begin
        result = {}
        Transaction.where(budget_id: @budget.id, account_id: credit_account_ids, deleted: false, transfer_account_id: cash_account_ids)
          .where("amount > 0").pluck(:account_id, :date, :amount).each do |account_id, date, amount|
          by_account = (result[date.beginning_of_month] ||= Hash.new(0))
          by_account[account_id] += amount
        end
        result
      end
    end

    # [date, has funding or payment activity] for every live row of the
    # plan's card accounts, by account (only cards are asked for, #479): a row
    # with a category or a transfer, or a split with a categorized line, counts.
    def activity_dates
      @activity_dates ||= begin
        split_ids = SubTransaction.where(deleted: false).where.not(category_id: nil)
          .where(transaction_id: Transaction.where(budget_id: @budget.id, deleted: false).select(:id)).distinct.pluck(:transaction_id).to_set
        card_accounts = @budget.accounts.where(type: Account::CREDIT_TYPES).select(:id)
        Transaction.where(budget_id: @budget.id, deleted: false, account_id: card_accounts)
          .pluck(:id, :account_id, :date, :category_id, :transfer_account_id)
          .each_with_object({}) do |(id, account_id, date, category_id, transfer_account_id), result|
          (result[account_id] ||= []) << [ date, !category_id.nil? || !transfer_account_id.nil? || split_ids.include?(id) ]
        end
      end
    end

    def compute_funded(month)
      result = Hash.new(0)
      return result if credit_account_ids.empty?

      categories_with_rows.fetch(month, []).each do |category, current, start|
        credit_activity = ledger.category_credit_activity(category.id, month)
        credit_total = -credit_activity

        balance_end = start + current.budgeted.to_i + current.activity.to_i
        credit_short = 0
        if balance_end.negative?
          _cash, credit_short = MonthCategory.overspend_split(balance_end, credit_activity)
        end
        pool = credit_total - credit_short

        # Deterministic replay approximates the documented purchase move ("YNAB
        # automatically moves the money to cover the purchase" -
        # Handling Credit Cards in YNAB: An Overview): the category's
        # funded pool covers this month's credit transactions in funding
        # order (see the class comment); a categorized refund moves money
        # back into the pool (and out of that card's payment category)
        # where it lands.
        entries = card_rows.fetch([ month, category.id ], [])
        # Every amount here is the ledger's debt part, so a refund counts
        # only as far as it pays off debt (#433) [inferred]. Refunds reduce
        # net funded spending but also release funds for other purchases.
        # Start with the gross covered pool; subtract refunds once, during
        # replay (including refund-only months).
        pool += entries.sum { |_order, _account_id, amount| [ amount, 0 ].max }
        pool = [ pool, 0 ].max
        entries.sort_by(&:first).each do |_order, account_id, amount|
          if amount.negative?
            covered = [ -amount, pool ].min
            result[account_id] += covered
            pool -= covered
          else
            result[account_id] -= amount
          end
        end
      end
      result
    end

    # Per month, the categories that have a row in it, with that row and the
    # balance the category carries into the month (a negative balance resets
    # to zero after each earlier month). A category with no row in a month
    # funds nothing in it.
    def categories_with_rows
      @categories_with_rows ||= begin
        categories = @budget.categories.not_deleted.where(internal: false, payment_account_id: nil).order(:id).to_a
        rows = MonthCategory.where(category_id: categories.map(&:id)).group_by(&:category_id)
        result = {}
        categories.each do |category|
          start = 0
          rows.fetch(category.id, []).sort_by(&:month).each do |row|
            (result[row.month] ||= []) << [ category, row, start ]
            start += row.budgeted.to_i + row.activity.to_i
            start = 0 if start.negative?
          end
        end
        result
      end
    end

    # The card rows of each month and category, as [order, account, debt
    # part]: a split counts through its live lines, never through its
    # parent too. A line is ordered after the row's public id by (created_at,
    # id).
    def card_rows
      @card_rows ||= begin
        result = {}
        Transaction.not_deleted.where(budget_id: @budget.id, account_id: credit_account_ids).includes(:sub_transactions).each do |transaction|
          month = transaction.date.beginning_of_month
          live = transaction.sub_transactions.reject(&:deleted?)
          if live.any?
            live.each do |sub|
              next if sub.category_id.nil?

              (result[[ month, sub.category_id ]] ||= []) << [ [ transaction.date, transaction.public_id, sub.created_at, sub.id ], transaction.account_id, ledger.sub_credit_amount(sub) ]
            end
          elsif transaction.category_id
            (result[[ month, transaction.category_id ]] ||= []) << [ [ transaction.date, transaction.public_id ], transaction.account_id, ledger.credit_amount(transaction) ]
          end
        end
        result
      end
    end

    def ledger
      @ledger ||= CreditCardLedger.new(@budget)
    end

    def cash_account_ids
      @cash_account_ids ||= @budget.accounts.not_deleted.where(type: %w[checking savings cash], on_budget: true).pluck(:id)
    end

    def credit_account_ids
      @credit_account_ids ||= @budget.accounts.not_deleted.select(&:credit?).map(&:id)
    end
end
