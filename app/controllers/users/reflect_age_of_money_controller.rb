module Users
  # Reflect > Age of Money (#312). Read-only and server-rendered. No date,
  # category or account filters and no export button [reference]. Below the
  # unlock threshold the page shows the empty card; above it the "Current" card
  # and the area chart of month-end values. The unlock rule and the
  # calculation are [unverified] in the reference; see AgeOfMoney.
  class ReflectAgeOfMoneyController < ApplicationController
    include ReflectFilters

    layout "app_shell"

    before_action :set_budget

    def show
      @today = Date.current
      @current = AgeOfMoney.new(@budget)
      @points = chart_points
    end

    private
      # One point per month from the earliest cash-account data month to the
      # current month [engineering; point spacing is unverified]. Months below
      # the unlock threshold carry no value and no dot.
      def chart_points
        first = @budget.transactions.not_deleted.joins(:account)
          .where(accounts: { type: AgeOfMoney::CASH_TYPES, deleted: false }).minimum(:date)&.beginning_of_month
        return [] unless first

        current_month = @today.beginning_of_month
        months = []
        month = first
        while month <= current_month
          months << month
          month = month.next_month
        end
        months.map do |m|
          on = [ m.end_of_month, @today ].min
          { month: m, days: AgeOfMoney.new(@budget, on: on).days }
        end
      end
  end
end
