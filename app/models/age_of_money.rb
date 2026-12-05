# Age of Money (#312), from the capture addendum on issue #312
# (https://github.com/patricklinpl/budgetify/issues/312#issuecomment-7432263262).
#
# The unlock rule and the calculation are [unverified] in the reference: the
# capture only shows that 7 added transactions left the empty state and 11
# (1 inflow + 10 outflows, 9 categorized and 1 not) produced the populated
# page. The choices here are [engineering]: cash accounts are checking,
# savings and cash; the page unlocks at 10 non-deleted transactions on those
# accounts (YNAB's card asks for "a minimum of 10 transactions"); the number is
# the amount-weighted average, over the last 10 outflows, of the days between
# each outflow and the inflow that funded it, matching inflows first-in
# first-out. An outflow portion with no matching inflow counts as 0 days old.
# All of this is display-only and read-only.
class AgeOfMoney
  CASH_TYPES = %w[checking savings cash].freeze # [unverified] which accounts count
  MINIMUM_TRANSACTIONS = 10 # [unverified] the exact unlock rule
  WINDOW = 10 # outflows averaged [unverified]

  def initialize(budget, on: Date.current)
    @budget = budget
    @on = on
  end

  def unlocked?
    transactions.count >= MINIMUM_TRANSACTIONS
  end

  # Whole days, or nil when there is nothing to average yet.
  def days
    return nil unless unlocked?

    outflows = transactions.where("amount < 0").order(date: :desc, id: :desc).limit(WINDOW).to_a
    return nil if outflows.empty?

    pool = transactions.where("amount > 0").order(:date, :id).pluck(:date, :amount)
    aged = 0
    spent = 0
    outflows.each do |outflow|
      need = -outflow.amount
      spent += need
      # [engineering] only an inflow on or before the outflow's date can fund
      # it; a later inflow never does, so an outflow dated before its funding
      # inflow counts as 0 days old and the age can never go negative.
      while need.positive? && pool.any? && pool.first[0] <= outflow.date
        date, amount = pool.first
        use = [ amount, need ].min
        aged += (outflow.date - date).to_i * use
        need -= use
        amount -= use
        if amount <= 0
          pool.shift
        else
          pool[0] = [ date, amount ]
        end
      end
    end
    (aged.to_f / spent).floor
  end

  private
    def transactions
      @transactions ||= @budget.transactions.not_deleted.joins(:account)
        .where(accounts: { type: CASH_TYPES, deleted: false }).where("date <= ?", @on)
    end
end
