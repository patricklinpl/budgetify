# Read-only report arithmetic for Reflect (#64). All money is integer
# milliunits; nothing here writes. Classification (how a Budgetify row maps to
# the reference's spending / income) is an engineering mapping, labeled:
#
#   Spending: category activity of on-budget accounts in ordinary categories
#     (not internal, not a Credit Card Payment category). Outflows are
#     positive spending; a refund into the same category reduces it. A split
#     counts through its sub-transactions. A transfer normally carries no
#     category, so a card payment is not spending. The writer does allow a
#     transfer row to carry an ordinary category (user-picked); such a row
#     counts as spending here because the category is what is summed. Whether
#     the reference does the same is unpinned [engineering, open].
#   Income: signed rows in the internal "Inflow: Ready to Assign" category,
#     excluding opening balances. A reconciliation adjustment on an on-budget
#     account lands there, which is how a reconciliation difference shows as
#     negative income (REPORT-02).
#   Tracking accounts carry no category and never count in either.
#
# Loan payments with a paired category (REPORT-LOAN-01) need loan paired
# categories that Budgetify does not create yet (#66); they are not mapped here.
class ReportQuery
  Row = Struct.new(:date, :amount, :category, :account, :transaction, keyword_init: true)

  # Stands in for the category of an uncategorized outflow (#312, Spending
  # Trends only). [reference, Trends capture 2026-12-04] the chart segment and
  # tooltip read "Uncategorized Transactions".
  UncategorizedGroup = Struct.new(:name, keyword_init: true)
  Uncategorized = Struct.new(:name, :category_group, :internal, keyword_init: true) do
    def payment? = false
  end
  UNCATEGORIZED_NAME = "Uncategorized Transactions".freeze
  UNCATEGORIZED = Uncategorized.new(name: UNCATEGORIZED_NAME, category_group: UncategorizedGroup.new(name: UNCATEGORIZED_NAME), internal: false).freeze

  attr_reader :start_month, :end_month

  def initialize(budget, start_month:, end_month: start_month, account_ids: nil, category_ids: nil, include_uncategorized: false)
    @budget = budget
    @start_month = start_month.beginning_of_month
    @end_month = end_month.beginning_of_month
    raise ArgumentError, "end month is before start month" if @end_month < @start_month
    @account_ids = account_ids&.to_a
    @category_ids = category_ids&.to_a
    @include_uncategorized = include_uncategorized
  end

  def first_day = @start_month
  def last_day = @end_month.end_of_month
  def days = (last_day - first_day).to_i + 1
  def months = (@end_month.year * 12 + @end_month.month) - (@start_month.year * 12 + @start_month.month) + 1

  # Spending rows, each with a positive amount for an outflow.
  def spending_rows
    @spending_rows ||= begin
      rows = []
      transactions.where.not(category_id: nil).includes(:category, :account, :sub_transactions).each do |tx|
        next if tx.sub_transactions.any?
        rows << spending_row(tx, tx.category, tx.amount)
      end
      on_scoped_transactions.includes(sub_transactions: :category, account: []).each do |tx|
        tx.sub_transactions.each do |sub|
          next if sub.deleted || sub.category.nil?
          rows << spending_row(tx, sub.category, sub.amount)
        end
      end
      rows.concat(uncategorized_rows) if @include_uncategorized
      rows.compact
    end
  end

  def spending_total = spending_rows.sum(&:amount)

  def spending_by_category
    spending_rows.group_by(&:category).transform_values { |rows| rows.sum(&:amount) }
  end

  def spending_by_group
    spending_rows.group_by { |row| row.category.category_group }.transform_values { |rows| rows.sum(&:amount) }
  end

  def spending_by_account
    spending_rows.group_by(&:account).transform_values { |rows| rows.sum(&:amount) }
  end

  def spending_by_month
    spending_rows.group_by { |row| row.date.beginning_of_month }.transform_values { |rows| rows.sum(&:amount) }
  end

  # Every month in the range, in order, with its spending (0 for a month with
  # no rows) and its deviation from the range average. Deviation is exact
  # (Rational milliunits); percent is tenths via Rounding.percent_tenths, nil
  # when the average is zero. Engineering: the audit pins the two numbers for
  # Oct/Nov only, the base (range average) is inferred from them.
  TrendMonth = Struct.new(:month, :amount, :deviation, :percent, keyword_init: true)

  def trend
    by_month = spending_by_month
    average = monthly_average
    (0...months).map do |offset|
      month = @start_month.next_month(offset)
      amount = by_month.fetch(month, 0)
      deviation = amount - average
      TrendMonth.new(month: month, amount: amount, deviation: deviation, percent: Rounding.percent_tenths(deviation, average))
    end
  end

  # category => { month => spending } for cells that have rows. Rows that net to
  # zero keep their cell; months with no rows have no key.
  def spending_by_category_month
    spending_rows.group_by(&:category).transform_values do |rows|
      rows.group_by { |row| row.date.beginning_of_month }.transform_values { |r| r.sum(&:amount) }
    end
  end

  # Signed income (an outflow into the inflow category is negative).
  def income_total
    income_rows.sum(&:amount)
  end

  # month => signed income, for months that have income rows.
  def income_by_month
    income_rows.group_by { |row| row.date.beginning_of_month }.transform_values { |rows| rows.sum(&:amount) }
  end

  # payee => { month => signed income } for the Income v Expense source rows
  # (#312). An income source is the payee [unverified: the capture plan had no
  # income, so the source-row shape is inferred].
  def income_by_source_month
    income_rows.group_by { |row| row.transaction.payee }.transform_values do |rows|
      rows.group_by { |row| row.date.beginning_of_month }.transform_values { |r| r.sum(&:amount) }
    end
  end

  # Spending cells as [group, [category, ...]] pairs in plan order (groups and
  # categories in the order shown on the plan, #411) [reference, grid CSV ordering]. The empty
  # Uncategorized group sorts after the first plan-order group, the one
  # captured position; the full ordering rule is [unverified].
  def spending_grid
    by_category = spending_by_category_month
    ordinary = by_category.keys.reject { |category| category.equal?(UNCATEGORIZED) }
    rows = ordinary.group_by(&:category_group).sort_by { |group, _| [ group.position || -Float::INFINITY, group.id ] }
      .map { |group, categories| [ group, categories.sort_by { |category| [ category.position || -Float::INFINITY, category.id ] } ] }
    if by_category.key?(UNCATEGORIZED)
      rows.insert([ rows.empty? ? 0 : 1, rows.size ].min, [ nil, [ UNCATEGORIZED ] ])
    end
    rows
  end

  def income_rows
    @income_rows ||= begin
      inflow = @budget.categories.find_by(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
      return [] unless inflow
      scope = on_budget_transactions.where(category_id: inflow.id, opening_balance: false)
      scope = scope.where(account_id: @account_ids) if @account_ids
      scope.includes(:account).map { |tx| Row.new(date: tx.date, amount: tx.amount, category: inflow, account: tx.account, transaction: tx) }
    end
  end

  # Net is income minus expenses (spending).
  def net_total = income_total - spending_total

  # Averages in milliunits, exact (Rational); display rounding is in Rounding.
  def monthly_average(total = spending_total) = Rational(total, months)
  def daily_average(total = spending_total) = Rational(total, days)

  # account => { month => balance at month end } across the range, with
  # transactions before the range folded into the opening balance.
  # [engineering] for the Net Worth page and export (#312).
  def net_worth_by_account_month(accounts)
    scope = @budget.transactions.not_deleted.where(account_id: accounts.map(&:id)).where("date <= ?", last_day)
    before = scope.where("date < ?", first_day).group(:account_id).sum(:amount)
    deltas = Hash.new { |hash, key| hash[key] = Hash.new(0) }
    scope.where(date: first_day..last_day).pluck(:account_id, :date, :amount).each do |account_id, date, amount|
      deltas[account_id][date.beginning_of_month] += amount
    end
    list = (0...months).map { |offset| @start_month.next_month(offset) }
    accounts.index_with do |account|
      running = before[account.id].to_i
      list.map { |month| [ month, running += deltas[account.id][month] ] }.to_h
    end
  end

  # account_id => its first transaction month, for the blank cells before an
  # account had data in the Net Worth export [reference].
  def first_data_months(accounts)
    @budget.transactions.not_deleted.where(account_id: accounts.map(&:id)).group(:account_id).minimum(:date)
      .transform_values(&:beginning_of_month)
  end

  # Net worth at the end of a month: asset accounts and debt accounts, each
  # signed by the account's balance at that date, from non-deleted rows dated on
  # or before the month end. Tracking accounts are included unless excluded.
  def net_worth(on:, include_tracking: true)
    accounts = @budget.accounts.not_deleted
    accounts = accounts.where(on_budget: true) unless include_tracking
    accounts = accounts.where(id: @account_ids) if @account_ids
    sums = @budget.transactions.not_deleted.where(account_id: accounts.select(:id)).where("date <= ?", on.end_of_month).group(:account_id).sum(:amount)
    balances = accounts.map { |account| sums[account.id].to_i }
    assets = balances.select(&:positive?).sum
    debts = -balances.select(&:negative?).sum
    { assets: assets, debts: debts, net_worth: assets - debts }
  end

  # Rounding helpers (engineering, labeled). Money ties go to the even cent
  # (matches the audit's 176.605 -> 176.60, 166.605 -> 166.60 and 156.605 ->
  # 156.60). Percent ties go away from zero (matches the audit's -49916.05% ->
  # -49916.1%). The audit pins only those tie values; other ties are not known.
  module Rounding
    module_function

    # Returns whole cents (Integer) for a milliunit amount (Integer or Rational).
    def cents(milliunits)
      (Rational(milliunits) / 10).round(half: :even)
    end

    def percent_tenths(numerator, denominator)
      return nil if denominator.zero?
      value = Rational(numerator * 1000, denominator.abs)
      value.round(half: :up) / 10.0
    end
  end

  private
    def on_scoped_transactions
      scope = on_budget_transactions
      scope = scope.where(account_id: @account_ids) if @account_ids
      scope
    end

    def transactions
      scope = on_scoped_transactions.where.not(category_id: ordinary_excluded_category_ids)
      scope = scope.where(category_id: @category_ids) if @category_ids
      scope
    end

    # [reference, Trends capture 2026-12-04] an uncategorized outflow counts as
    # spending. [unverified, not captured] uncategorized inflows, transfers,
    # splits without a category, and reconciliation adjustments with no
    # category are left out here.
    def uncategorized_rows
      on_scoped_transactions.where(category_id: nil, transfer_account_id: nil, opening_balance: false)
        .where("amount < 0").where("memo IS NULL OR memo <> ?", Account::RECONCILIATION_MEMO)
        .includes(:account, :sub_transactions).filter_map do |tx|
        next if tx.sub_transactions.any?
        Row.new(date: tx.date, amount: -tx.amount, category: UNCATEGORIZED, account: tx.account, transaction: tx)
      end
    end

    def on_budget_transactions
      @budget.transactions.not_deleted.where(date: first_day..last_day)
        .where(account_id: @budget.accounts.where(on_budget: true).select(:id))
    end

    def ordinary_excluded_category_ids
      @budget.categories.where("internal = ? OR payment_account_id IS NOT NULL", true).select(:id)
    end

    def spending_row(tx, category, amount)
      return if category.internal || category.payment?
      return if @category_ids && !@category_ids.include?(category.id)
      Row.new(date: tx.date, amount: -amount, category: category, account: tx.account, transaction: tx)
    end
end
