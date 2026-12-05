module Users
  # Net Worth filter handling (#312): the date range button (same presets as the
  # other Reflect reports) and the accounts picker (Cash, Credit, Tracking and
  # Closed groups; a loan is listed under Tracking) [reference]. No category
  # filter [reference]. Last 12 Months is the default on load, clamped to the
  # earliest data month [reference]; other presets clamp the same way
  # [engineering]. Read-only; unknown ids are ignored.
  module NetWorthFilters
    extend ActiveSupport::Concern

    private
      def set_net_worth_filters
        @today = Date.current.beginning_of_month
        @presets = ReflectFilters::PRESETS
        @start_month, @end_month = month_range
        @span = (@end_month.year * 12 + @end_month.month) - (@start_month.year * 12 + @start_month.month) + 1
        @months = (0...@span).map { |offset| @start_month.next_month(offset) }
        @accounts = @budget.accounts.not_deleted.order(:name)
        @account_filter = @accounts.where(public_id: Array(params[:accounts])).to_a
      end

      # Accounts in scope for the report and export, in creation order
      # [engineering; the export row order rule is unverified].
      def scoped_accounts
        (@account_filter.any? ? @account_filter : @accounts).sort_by(&:id)
      end

      def month_range
        start = parse_month(params[:start])
        finish = parse_month(params[:end])
        return [ start, finish ] if start && finish && finish >= start
        first, last = preset_range(params[:range].to_s)
        first = clamp_to_data(first)
        first = last if first > last
        [ first, last ]
      end

      # Last 12 Months is the Net Worth default [reference].
      def preset_range(key)
        case key
        when "this_month" then [ @today, @today ]
        when "last_3" then [ @today << 2, @today ]
        when "last_6" then [ @today << 5, @today ]
        when "ytd" then [ Date.new(@today.year, 1, 1), @today ]
        when "last_year" then [ Date.new(@today.year - 1, 1, 1), Date.new(@today.year - 1, 12, 1) ]
        when "all" then [ earliest_month || @today, @today ]
        else [ @today << 11, @today ]
        end
      end

      def earliest_month
        @earliest_month ||= @budget.transactions.not_deleted.minimum(:date)&.beginning_of_month
      end

      def clamp_to_data(start)
        earliest_month ? [ start, earliest_month ].max : start
      end
  end
end
