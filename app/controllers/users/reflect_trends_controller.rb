module Users
  # Reflect > Spending Trends (#64 REPORT-02/07). Read-only and server-rendered;
  # every number comes from ReportQuery. Shape follows the capture on issue #64
  # (https://github.com/patricklinpl/budgetify/issues/64#issuecomment-7419328376):
  # a headline (Average Monthly Spending, Total Spending), a stacked column chart
  # by category group, and a table of every month in range, newest first, with
  # its difference from the average. Lookups are scoped to the current user's
  # plan; ids that are not in this plan are ignored. Bad month params fall back
  # to the default range [engineering].
  class ReflectTrendsController < ApplicationController
    layout "app_shell"

    PRESETS = [
      [ "this_month", "This Month" ], [ "last_3", "Last 3 Months" ], [ "last_6", "Last 6 Months" ],
      [ "last_12", "Last 12 Months" ], [ "ytd", "Year To Date" ], [ "last_year", "Last Year" ], [ "all", "All Dates" ]
    ].freeze

    before_action :set_budget

    def show
      @today = Date.current.beginning_of_month
      @presets = PRESETS
      @start_month, @end_month = month_range
      @span = (@end_month.year * 12 + @end_month.month) - (@start_month.year * 12 + @start_month.month) + 1
      @accounts = @budget.accounts.not_deleted.where(on_budget: true, closed: false).order(:name)
      @category_options = @budget.categories.not_deleted.joins(:category_group)
        .where(internal: false, payment_account_id: nil).order("category_groups.name", :name)
      @account_filter = @accounts.where(public_id: Array(params[:accounts])).to_a
      # [reference, capture 2026-12-04] "Uncategorized Transactions" is checked by
      # default under All Categories. A submitted picker carries filtered=1 so an
      # empty selection means nothing is selected, not everything.
      @category_filtered = params[:filtered] == "1" || params[:categories].present?
      @category_filter = @category_filtered ? @category_options.where(public_id: Array(params[:categories])).to_a : @category_options.to_a
      @include_uncategorized = @category_filtered ? params[:uncategorized] == "1" : true
      @all_categories = @category_filter.size == @category_options.size && @include_uncategorized
      @report = ReportQuery.new(@budget, start_month: @start_month, end_month: @end_month,
        account_ids: (@account_filter.map(&:id) if @account_filter.any?),
        category_ids: (@category_filter.map(&:id) unless @all_categories),
        include_uncategorized: @include_uncategorized)
      @trend = @report.trend
      @columns = chart_columns
      @axis = axis_for(@columns.map { |c| c[:total] }.max.to_i)
      @fmt = @budget.currency_format
    end

    private
      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end

      # Last 3 Months is the default (Oct 2026 - Dec 2026 on Dec 4) [reference].
      def month_range
        start = parse_month(params[:start])
        finish = parse_month(params[:end])
        return [ start, finish ] if start && finish && finish >= start
        preset_range(params[:range].to_s)
      end

      def preset_range(key)
        case key
        when "this_month" then [ @today, @today ]
        when "last_6" then [ @today << 5, @today ]
        when "last_12" then [ @today << 11, @today ]
        when "ytd" then [ Date.new(@today.year, 1, 1), @today ]
        when "last_year" then [ Date.new(@today.year - 1, 1, 1), Date.new(@today.year - 1, 12, 1) ]
        when "all"
          earliest = @budget.transactions.not_deleted.where(opening_balance: false).minimum(:date)
          [ earliest ? earliest.beginning_of_month : @today, @today ]
        else [ @today << 2, @today ]
        end
      end

      def parse_month(text)
        return nil unless text.to_s.match?(/\A\d{4}-\d{2}\z/)
        Date.strptime(text, "%Y-%m")
      rescue ArgumentError
        nil
      end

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
