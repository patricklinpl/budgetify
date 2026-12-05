# Reflect > Income v Expense export (#312): one CSV with income and expenses by
# month. Shapes are [reference] from the YNAB capture on issue #64
# (https://github.com/patricklinpl/budgetify/issues/64#issuecomment-7419328376)
# unless marked [unverified] or [engineering].
#
# [reference] One CSV, UTF-8, CRLF, no trailing newline, named
# ynab-reflect-income-expense-YYYY-MM-DD.csv in the reference; here
# budgetify-reflect-income-expense-YYYY-MM-DD.csv with the brand substituted,
# same as the plan export [engineering]. Header "Category", one "Mon YYYY"
# column per month in
# range (oldest first), then "Average","Total". Rows: "All Income Sources",
# "Total Income", then for each expense group its name followed by its
# categories, then "Total Expenses" and "Net Income". There are no
# "Total <group>" rows; a group row carries the group's totals. Numbers are
# plain with two decimals and a minus sign, no dollar sign, no thousands
# separator (0.00, -300.00). Expenses are negative, the average is Total /
# months in range, Net Income is income minus expenses.
#
# [unverified] with income present: one row per income source between "All
# Income Sources" and "Total Income" is inferred from the page (the capture
# plan had no income), and a source is the payee. An uncategorized outflow
# shows as an "Uncategorized" row placed by the same rule as the Trends grid
# [engineering]; it was not captured here.
class IncomeExpenseExport
  def initialize(report, budget, now: Time.current)
    @report = report
    @budget = budget
    @now = now
  end

  def filename = "budgetify-reflect-income-expense-#{@now.strftime('%Y-%m-%d')}.csv" # [engineering] brand in the name

  def csv
    rows = [ quote_row([ "Category", *month_labels, "Average", "Total" ]) ]
    income_cells = @report.income_by_month
    income_amounts = months.map { |month| income_cells[month] || 0 }
    rows << row("All Income Sources", income_amounts)
    @report.income_by_source_month.sort_by { |payee, _| payee&.name.to_s }.each do |payee, by_month|
      rows << row(payee&.name.to_s, months.map { |month| by_month[month] || 0 })
    end
    rows << row("Total Income", income_amounts)
    expense_amounts = months.map { |month| 0 }
    cells = @report.spending_by_category_month
    @report.spending_grid.each do |group, categories|
      group_amounts = months.map { |month| -categories.sum { |category| cells.dig(category, month) || 0 } }
      expense_amounts = expense_amounts.zip(group_amounts).map { |a, b| a + b }
      rows << row(group&.name || "Uncategorized", group_amounts)
      categories.each do |category|
        # The empty group's pseudo-category shows as "Uncategorized", matching
        # the Trends grid [engineering; not captured for this report].
        label = category.equal?(ReportQuery::UNCATEGORIZED) ? "Uncategorized" : category.name
        rows << row(label, months.map { |month| -(cells.dig(category, month) || 0) })
      end
    end
    rows << row("Total Expenses", expense_amounts)
    rows << row("Net Income", income_amounts.zip(expense_amounts).map { |a, b| a + b })
    rows.join("\r\n")
  end

  private
    def months
      @months ||= (0...@report.months).map { |offset| @report.start_month.next_month(offset) }
    end

    def month_labels = months.map { |month| month.strftime("%b %Y") }

    def row(label, amounts)
      total = amounts.sum
      ([ quote(label) ] + (amounts + [ Rational(total, months.size), total ]).map { |value| plain(value) }).join(",")
    end

    def quote(text) = "\"#{text.to_s.gsub('"', '""')}\""
    def quote_row(cells) = cells.map { |cell| quote(cell) }.join(",")

    # Plain two-decimal number with a minus sign, no dollar sign, no thousands
    # separator [reference]. Rounding via ReportQuery::Rounding.
    def plain(value)
      cents = ReportQuery::Rounding.cents(value)
      "#{'-' if cents.negative?}#{cents.abs / 100}.#{format('%02d', cents.abs % 100)}"
    end
end
