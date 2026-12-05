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
    end
  end
end
