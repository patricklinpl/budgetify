module Users
  # Reflect > Spending Trends (#64 REPORT-02/07). Read-only and server-rendered;
  # every number comes from ReportQuery. Shape follows the capture on issue #64
  # (https://github.com/patricklinpl/budgetify/issues/64#issuecomment-7419328376):
  # a headline (Average Monthly Spending, Total Spending), a stacked column chart
  # by category group, and a table of every month in range, newest first, with
  # its difference from the average. Lookups are scoped to the current user's
  # plan; ids that are not in this plan are ignored. Bad month params fall back
  # to the default range [engineering]. Filter handling is shared with the other
  # Reflect reports in ReflectFilters.
  class ReflectTrendsController < ApplicationController
    include ReflectFilters

    layout "app_shell"

    before_action :set_budget, :set_reflect_filters

    def show
      @report = build_report
      @trend = @report.trend
      @columns = chart_columns
      @axis = axis_for(@columns.map { |c| c[:total] }.max.to_i)
      @fmt = @budget.currency_format
    end

    private
      # One stacked column per month with net spending, segments by category
      # group (largest first, ties by name). A month with no spending has no
      # column [reference]. A group whose refunds exceed its spending has no
      # segment [engineering].
      def chart_columns
        by_month = @report.spending_rows.group_by { |row| row.date.beginning_of_month }
        @trend.filter_map do |entry|
          rows = by_month[entry.month]
          next unless rows
          segments = rows.group_by { |row| row.category.category_group }.map { |group, group_rows| { name: group.name, amount: group_rows.sum(&:amount) } }
            .select { |segment| segment[:amount].positive? }.sort_by { |segment| [ -segment[:amount], segment[:name] ] }
          total = segments.sum { |segment| segment[:amount] }
          next if total <= 0
          { month: entry.month, segments: segments, total: total }
        end
      end

      # Y axis: the smallest 1/2/5 step that gives at most 8 ticks, topped one step
      # above the tallest column's next multiple: $0 to $400 in $50 steps for a
      # $333.21 month [reference, one data point]. The one-step headroom rule and
      # the step choice for other heights are [unverified] guesses that fit it.
      def axis_for(max_milliunits)
        dollars = [ max_milliunits / 1000.0, 1 ].max
        step = [ 1, 2, 5 ].product([ 1, 10, 100, 1000, 10_000, 100_000 ]).map { |a, b| a * b }.sort.find { |s| dollars / s <= 8 }
        top = (dollars / step).ceil * step + step
        { step: step, top: top, ticks: (0..(top / step)).map { |i| i * step } }
      end
  end
end
