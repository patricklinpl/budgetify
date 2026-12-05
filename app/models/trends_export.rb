# Reflect > Spending Trends export (#312): one ZIP holding the category-by-month
# grid CSV and the transactions behind the report. Shapes are [reference] from
# the YNAB captures on issue #64
# (https://github.com/patricklinpl/budgetify/issues/64#issuecomment-7419328376
# and the Uncategorized follow-up .../issues/64#issuecomment-7429767101) unless
# marked [unverified] or [engineering].
#
# [reference] File names: a ZIP holding the grid CSV and the transactions CSV,
# named ynab-reflect-spending-trends-YYYY-MM-DD(.zip/-transactions.csv) in the
# reference; here they are budgetify-reflect-spending-trends-YYYY-MM-DD.* with
# the brand substituted, same as the plan export [engineering]. Both files
# UTF-8, CRLF, no trailing newline.
#
# [reference] Grid: header "Category Group","Category", one "Mon YYYY" column
# per month in range (oldest first), then "Average","Total". One row per
# category that had spending in range, in plan order; categories with no
# spending are omitted and there is no total row. Text quoted, numbers plain
# with two decimals and a minus sign, no dollar sign, no thousands separator.
# Outflows are negative. Empty months show 0.00. Average is Total / months in
# range. An uncategorized outflow shows as an empty group with the category
# "Uncategorized".
#
# [reference] Transactions: the same 11 columns as the plan register export,
# newest first. Split lines have an empty payee and memo here, unlike the plan
# register export. An uncategorized row keeps its memo and shows an empty payee,
# category group and category.
#
# [engineering] the date follows the plan's date format setting, formula
# guarding matches PlanExport, and same-date rows order newest entry first; all
# three are [unverified] in the reference. Whether income rows ever appear is
# [unverified]; they are not part of the spending report, so they are left out.
class TrendsExport
  GRID_HEADER_GROUP = "Category Group".freeze
  GRID_HEADER_CATEGORY = "Category".freeze

  def initialize(report, budget, now: Time.current)
    @report = report
    @budget = budget
    @now = now
  end

  def stamp = @now.strftime("%Y-%m-%d")
  def base_name = "budgetify-reflect-spending-trends-#{stamp}" # [engineering] brand in the name
  def zip_filename = "#{base_name}.zip"

  def zip
    ZipArchive.new(@now).add("#{base_name}.csv", grid_csv).add("#{base_name}-transactions.csv", transactions_csv).to_s
  end

  # The category-by-month grid.
  def grid_csv
    labels = month_labels
    rows = [ quote_row([ GRID_HEADER_GROUP, GRID_HEADER_CATEGORY, *labels, "Average", "Total" ]) ]
    cells = @report.spending_by_category_month
    @report.spending_grid.each do |group, categories|
      categories.each do |category|
        amounts = months.map { |month| -(cells.dig(category, month) || 0) }
        total = amounts.sum
        rows << [ quote(group&.name.to_s), quote(grid_category_name(category)),
                  *(amounts + [ Rational(total, months.size), total ]).map { |value| plain(value) } ].join(",")
      end
    end
    rows.join("\r\n")
  end

  # The transactions behind the report, register layout, newest first.
  def transactions_csv
    lines = @report.spending_rows.sort_by { |row| [ row.date, row.transaction.id ] }.reverse
    preload(lines)
    ([ quote_row(PlanExport::REGISTER_HEADER) ] + lines.map { |row| transaction_row(row) }).join("\r\n")
  end

  private
    def months
      @months ||= (0...@report.months).map { |offset| @report.start_month.next_month(offset) }
    end

    def month_labels = months.map { |month| month.strftime("%b %Y") }

    # The Uncategorized cell name is "Uncategorized", not the picker's
    # "Uncategorized Transactions" [reference].
    def grid_category_name(category)
      category.equal?(ReportQuery::UNCATEGORIZED) ? "Uncategorized" : category.name
    end

    def preload(lines)
      transactions = Transaction.where(id: lines.map { |row| row.transaction.id }.uniq)
        .includes(:payee, :transfer_account, :sub_transactions).index_by(&:id)
      lines.each { |row| row.transaction = transactions[row.transaction.id] }
    end

    def transaction_row(row)
      tx = row.transaction
      split = tx.sub_transactions.any?
      uncategorized = row.category.equal?(ReportQuery::UNCATEGORIZED)
      group = uncategorized ? "" : row.category.category_group.name
      category = uncategorized ? "" : row.category.name
      payee = split ? "" : (tx.transfer_account ? "Transfer : #{tx.transfer_account.name}" : tx.payee&.name)
      memo = split ? "" : tx.memo
      [ quote(tx.account.name), quote(tx.flag_color.to_s.capitalize),
        quote(tx.date.strftime(PlanExport::DATE_FORMATS.fetch(@budget.date_format, "%m/%d/%Y"))),
        quote(guard(payee)), quote(uncategorized ? "" : "#{group}: #{category}"), quote(group), quote(category), quote(guard(memo)),
        money(row.amount.positive? ? row.amount : 0), money(row.amount.negative? ? -row.amount : 0), quote(tx.cleared.to_s.capitalize) ].join(",")
    end

    def guard(text) = text.present? && text.match?(PlanExport::FORMULA_START) ? "'#{text}" : text

    def quote(text) = "\"#{text.to_s.gsub('"', '""')}\""
    def quote_row(cells) = cells.map { |cell| quote(cell) }.join(",")

    # Plain two-decimal number with a minus sign, no dollar sign, no thousands
    # separator: -300.00, 0.00 [reference]. Rounding via ReportQuery::Rounding.
    def plain(value)
      cents = ReportQuery::Rounding.cents(value)
      "#{'-' if cents.negative?}#{cents.abs / 100}.#{format('%02d', cents.abs % 100)}"
    end

    # $10.00 / -$300.00, same as the plan register export [reference].
    def money(milliunits)
      cents = (milliunits.abs + 5) / 10
      "#{'-' if milliunits.negative? && cents.positive?}$#{cents / 100}.#{format('%02d', cents % 100)}"
    end
end
