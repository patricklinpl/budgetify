module Users
  # Reflect > Income v Expense (#312). Read-only and server-rendered; every
  # number comes from ReportQuery. Shape follows the capture on issue #64
  # (https://github.com/patricklinpl/budgetify/issues/64#issuecomment-7419328376):
  # a table with one column per month in range (oldest first, uppercase), plus
  # AVERAGE and TOTAL; an Income section, a collapsible Expense block per
  # category group with a "Total <group>" row, "Total Expenses" and a signed
  # Net Income row. The filter row is shared with Spending Trends
  # (ReflectFilters). Whether filters carry between tabs or persist across a
  # reload is [unverified].
  class ReflectIncomeExpenseController < ApplicationController
    include ReflectFilters

    layout "app_shell"

    before_action :set_budget, :set_reflect_filters

    def show
      @report = build_report
      @income = @report.income_by_month
      @sources = @report.income_by_source_month.sort_by { |payee, _| payee&.name.to_s }
      @cells = @report.spending_by_category_month
      @groups = @report.spending_grid
      @fmt = @budget.currency_format
      set_drilldown
    end

    private
      # REPORT-07 [reference T]: a category's month cell opens the exact
      # transactions behind it (the audit's Groceries October cell lists the
      # Savings, October 15, payee, 20 row). The drilldown is addressed by the
      # URL (drill = category public id or "uncategorized", drill_month =
      # YYYY-MM) so it survives a reload and keeps the filters [engineering].
      # It reads the same ReportQuery rows as the cell, so the listed rows sum
      # to the cell. A category outside this plan or the current filters, or a
      # month outside the range, shows no drilldown and is never an error
      # [engineering]. Income, group total and grand total cells are not linked
      # [engineering: the audit pins only a category cell].
      def set_drilldown
        @drill_month = parse_month(params[:drill_month])
        return unless @drill_month && @months.include?(@drill_month) && params[:drill].present?
        @drill_category = @cells.keys.find { |category| drill_key(category) == params[:drill].to_s }
        @drill_category = nil unless @drill_category && @cells.dig(@drill_category, @drill_month)
        return unless @drill_category
        @drill_rows = @report.spending_rows
          .select { |row| row.category == @drill_category && row.date.beginning_of_month == @drill_month }
          .sort_by { |row| [ row.date, row.transaction.id ] }
      end

      def drill_key(category)
        category.equal?(ReportQuery::UNCATEGORIZED) ? "uncategorized" : category.public_id
      end
      helper_method :drill_key
  end
end
