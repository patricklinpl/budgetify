module Users
  # Shared filter handling for the Reflect reports (#64): the date range button
  # (presets, previous/next arrows, custom months) and the category and account
  # pickers. Spending Trends and Income v Expense share the same filter row
  # [reference, capture 2026-12-04]. Read-only; bad params fall back to the
  # default range and unknown ids are ignored [engineering].
  module ReflectFilters
    extend ActiveSupport::Concern
    include ReflectCategoryFilters

    PRESETS = [
      [ "this_month", "This Month" ], [ "last_3", "Last 3 Months" ], [ "last_6", "Last 6 Months" ],
      [ "last_12", "Last 12 Months" ], [ "ytd", "Year To Date" ], [ "last_year", "Last Year" ], [ "all", "All Dates" ]
    ].freeze

    private
      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end

      def set_reflect_filters
        @today = Date.current.beginning_of_month
        @presets = PRESETS
        @start_month, @end_month = month_range
        @span = (@end_month.year * 12 + @end_month.month) - (@start_month.year * 12 + @start_month.month) + 1
        @months = (0...@span).map { |offset| @start_month.next_month(offset) }
        @accounts = @budget.accounts.not_deleted.where(on_budget: true, closed: false).order(:name)
        # An unchecked picker submits its marker without any account IDs.
        # Supplied but unrecognized IDs still fall back to the unfiltered report.
        @account_filter = @accounts.where(public_id: Array(params[:accounts])).to_a
        picker_submitted = params[:accounts_filtered] == "1"
        @all_accounts = if @account_filter.empty?
          !picker_submitted || params.key?(:accounts)
        else
          picker_submitted && @account_filter.size == @accounts.size
        end
        set_category_filters
      end

      def build_report
        ReportQuery.new(@budget, start_month: @start_month, end_month: @end_month,
          account_ids: (@account_filter.map(&:id) unless @all_accounts),
          category_ids: (@category_filter.map(&:id) unless @all_categories),
          include_uncategorized: @include_uncategorized)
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
  end
end
