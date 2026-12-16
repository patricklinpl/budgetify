module Users
  # Reflect > Net Worth (#312). Read-only and server-rendered; every number
  # comes from ReportQuery. Shape follows the capture on issue #312
  # (https://github.com/patricklinpl/budgetify/issues/312#issuecomment-7432225585):
  # a summary (Net Worth, Assets, Debts, Change in Net Worth with arrow and
  # percent), paired assets/debts columns per month with a net-worth line, and
  # a table of every month in range, newest first, with its monthly change.
  class ReflectNetWorthController < ApplicationController
    include ReflectFilters
    include NetWorthFilters

    layout "app_shell"

    before_action :set_budget, :set_net_worth_filters

    def show
      accounts = scoped_accounts
      # The first monthly change compares the same accounts on both sides of the range boundary.
      @report = ReportQuery.new(@budget, start_month: @start_month, end_month: @end_month, account_ids: accounts.map(&:id))
      @series = @report.net_worth_by_account_month(accounts)
      @net_worth = @months.map { |month| [ month, @series.values.sum { |cells| cells[month] } ] }.to_h
      @before = @report.net_worth(on: @start_month << 1)[:net_worth]
      final = @series.values.map { |cells| cells[@end_month] }
      @assets = final.select(&:positive?).sum
      @debts = final.select(&:negative?).sum
      @change = @net_worth[@end_month] - @net_worth[@start_month]
      @change_percent = percent(@change, @net_worth[@start_month])
      @changes = monthly_changes
      @columns = chart_columns
      @axis = axis_for(@columns)
      @fmt = @budget.currency_format
    end

    private
      # Percent of the starting value; 0.0% when the starting value is 0 even
      # if the dollar change is not [reference]. The general formula is
      # [unverified]; this is change / |start|.
      def percent(change, base)
        ReportQuery::Rounding.percent_tenths(change, base.abs) || 0.0
      end

      # month => [change, percent] against the previous month; the first month
      # compares against the balance before the range [engineering].
      def monthly_changes
        previous = @before
        @months.map do |month|
          change = @net_worth[month] - previous
          result = [ month, [ change, percent(change, previous) ] ]
          previous = @net_worth[month]
          result
        end.to_h
      end

      # One pair of columns per month: assets (blue) and debts (red), plus the
      # net worth for the line. Every month in range appears, even zero months
      # [reference: X labels for every month].
      def chart_columns
        @months.map do |month|
          balances = @series.values.map { |cells| cells[month] }
          { month: month, assets: balances.select(&:positive?).sum, debts: balances.select(&:negative?).sum,
            net_worth: @net_worth[month] }
        end
      end

      # Y axis with a negative range [reference]. Smallest 1/2/5 step giving at
      # most 8 ticks, extended to whole steps above and below [engineering].
      def axis_for(columns)
        high = columns.map { |c| c[:assets] }.max.to_i
        low = columns.map { |c| c[:debts] }.min.to_i
        dollars_high = [ high / 1000.0, 0 ].max
        dollars_low = [ low / 1000.0, 0 ].min
        step = [ 1, 2, 5 ].product([ 1, 10, 100, 1000, 10_000, 100_000, 1_000_000 ]).map { |a, b| a * b }.sort
          .find { |s| (dollars_high - dollars_low) / s <= 8 }
        top = (dollars_high / step).ceil * step
        bottom = (dollars_low / step).floor * step
        top = step if top == bottom
        { step: step, top: top, bottom: bottom, ticks: (bottom..top).step(step).to_a }
      end
  end
end
