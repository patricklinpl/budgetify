# Export Plan (#62 EXPORT-01): one ZIP holding Register.csv (every transaction
# of every account) and Plan.csv (assigned, activity and available per category
# per month). Shapes below are [reference] from the YNAB capture on issue #62
# (https://github.com/patricklinpl/budgetify/issues/62#issuecomment-7419323615)
# unless marked [unverified] or [engineering].
#
# [reference] UTF-8 without a byte order mark, CRLF, no newline after the last
# row. Register.csv text fields are always double-quoted (empty ones too) and
# money is not quoted: $10.00, no thousands separator, Outflow and Inflow both
# filled. Plan.csv: quoted text, Month as "Mon YYYY", negatives -$300.00.
# Splits are one row per line, memo "Split (1/2) ", each line's own amount.
# Rows run newest first; the lines of one split keep their order (1/2 before 2/2). Closed accounts and scheduled transactions are
# included, scheduled ones dated at their next occurrence and Uncleared.
#
# [engineering] Payee and memo text that starts with = + - @ (or tab/CR) gets a
# leading apostrophe, the same guard the import applies (CsvImport), so a
# spreadsheet does not read it as a formula; text with a leading apostrophe
# already is left alone.
# [engineering] the date follows the plan's date format setting
# ([unverified] in the reference: the capture plan used DD/MM/YYYY). Flag shows
# the flag color ([unverified]). Same-date order is newest entry first
# ([unverified] in the reference). Dollar sign and two decimals are fixed; other
# currency settings are [unverified]. A parent memo is kept after the split
# label ("Split (1/2) memo") [unverified]. Plan.csv lists categories in creation
# order, skips deleted and internal ones, and runs from the earliest month with
# activity or an assignment to this month; hidden categories are included
# [unverified].
class PlanExport
  REGISTER_HEADER = [ "Account", "Flag", "Date", "Payee", "Category Group/Category", "Category Group", "Category", "Memo", "Outflow", "Inflow", "Cleared" ].freeze
  PLAN_HEADER = [ "Month", "Category Group/Category", "Category Group", "Category", "Assigned", "Activity", "Available" ].freeze
  FORMULA_START = /\A[=+\-@\t\r]/
  DATE_FORMATS = {
    "MM/DD/YYYY" => "%m/%d/%Y", "DD/MM/YYYY" => "%d/%m/%Y", "YYYY/MM/DD" => "%Y/%m/%d", "YYYY-MM-DD" => "%Y-%m-%d",
    "DD-MM-YYYY" => "%d-%m-%Y", "YYYY.MM.DD" => "%Y.%m.%d", "DD.MM.YYYY" => "%d.%m.%Y"
  }.freeze

  Line = Struct.new(:account, :flag, :date, :payee, :category, :memo, :amount, :cleared, :order, keyword_init: true)

  def initialize(budget, now: Time.current)
    @budget = budget
    @now = now
  end

  def stamp = @now.strftime("%Y-%m-%d %H-%M")
  def base_name = "#{safe_name(@budget.name)} as of #{stamp}"
  def zip_filename = "Budgetify Export - #{base_name}.zip" # [engineering] brand in the name

  def zip
    ZipArchive.new(@now).add("#{base_name} - Plan.csv", plan_csv).add("#{base_name} - Register.csv", register_csv).to_s
  end

  def register_csv
    rows = lines.sort_by { |line| [ line.date, line.order ] }.reverse
    ([ quote_row(REGISTER_HEADER) ] + rows.map { |line| register_row(line) }).join("\r\n")
  end

  def plan_csv
    categories = @budget.categories.not_deleted.includes(:category_group).where(internal: false).order(:id).to_a
    return quote_row(PLAN_HEADER) if categories.empty?
    rows = [ quote_row(PLAN_HEADER) ]
    months.each do |month|
      categories.each do |category|
        amounts = CategorySerializer.as_json(category, month: month)
        group = category.category_group.name
        rows << [ quote(month.strftime("%b %Y")), quote("#{group}: #{category.name}"), quote(group), quote(category.name),
                  money(amounts[:budgeted].to_i), money(amounts[:activity].to_i), money(amounts[:balance].to_i) ].join(",")
      end
    end
    rows.join("\r\n")
  end

  # #309 (#62 EXPORT-01 follow-up) [reference]: selecting register rows offers
  # "Export N Transaction(s)", which downloads one CSV with the same 11
  # columns and formatting as Register.csv, only the selected rows, CRLF, no
  # trailing newline. Selected scheduled rows export the way Register.csv
  # lists scheduled rows (next occurrence date, Uncleared) [engineering: the
  # capture offers Export on a selected scheduled row but does not show the
  # resulting file].
  def selected_register_csv(transactions:, scheduled: [])
    rows = lines_for(transactions, scheduled).sort_by { |line| [ line.date, line.order ] }.reverse
    ([ quote_row(REGISTER_HEADER) ] + rows.map { |line| register_row(line) }).join("\r\n")
  end

  # [reference] the capture's sanitized name reads "Selected Transactions for
  #  as of YYYY-MM-DD HH-MM.csv"; the blank is where the account name was
  # stripped, so the account name fills it [engineering].
  def selected_register_filename(account_name)
    "Selected Transactions for #{safe_name(account_name)} as of #{stamp}.csv"
  end

  private
    def safe_name(name) = name.to_s.gsub(%r{[\\/:*?"<>|]}, "-") # [unverified] special characters in the reference

    def months
      first = [ @budget.transactions.not_deleted.minimum(:date), MonthCategory.joins(:category).where(categories: { budget_id: @budget.id }).minimum(:month) ].compact.min
      current = Date.current.beginning_of_month
      start = first ? [ first.beginning_of_month, current ].min : current
      (0..((current.year * 12 + current.month) - (start.year * 12 + start.month))).map { |i| start >> i }
    end

    def lines
      posted = @budget.transactions.not_deleted.includes(:account, :payee, :category, :transfer_account, sub_transactions: [ :payee, :category, :transfer_account ])
      scheduled = @budget.scheduled_transactions.not_deleted.includes(:account, :payee, :category, :transfer_account, scheduled_sub_transactions: [ :payee, :category, :transfer_account ])
      lines_for(posted, scheduled)
    end

    # One Line per export row for the given records, in entry order.
    def lines_for(transactions, scheduled_transactions)
      list = []
      transactions.each do |tx|
        subs = tx.sub_transactions.reject(&:deleted)
        if subs.any?
          subs.each_with_index do |sub, i|
            list << line(tx.account, tx.flag_color, tx.date, sub.payee || tx.payee, sub.transfer_account || tx.transfer_account, sub.category, "Split (#{i + 1}/#{subs.size}) #{sub.memo.presence || tx.memo}", sub.amount, tx.cleared, tx.id * 1000 + (999 - i))
          end
        else
          list << line(tx.account, tx.flag_color, tx.date, tx.payee, tx.transfer_account, tx.category, tx.memo, tx.amount, tx.cleared, tx.id * 1000)
        end
      end
      scheduled_transactions.each do |st|
        subs = st.scheduled_sub_transactions.reject(&:deleted)
        base = 1_000_000_000 + st.id * 1000
        if subs.any?
          subs.each_with_index do |sub, i|
            list << line(st.account, st.flag_color, st.date_next, sub.payee || st.payee, sub.transfer_account || st.transfer_account, sub.category, "Split (#{i + 1}/#{subs.size}) #{sub.memo.presence || st.memo}", sub.amount, "uncleared", base + (999 - i))
          end
        else
          list << line(st.account, st.flag_color, st.date_next, st.payee, st.transfer_account, st.category, st.memo, st.amount, "uncleared", base)
        end
      end
      list
    end

    def line(account, flag, date, payee, transfer_account, category, memo, amount, cleared, order)
      payee_name = transfer_account ? "Transfer : #{transfer_account.name}" : payee&.name
      Line.new(account: account.name, flag: flag.to_s.capitalize, date: date, payee: payee_name, category: category, memo: memo, amount: amount.to_i, cleared: cleared.to_s.capitalize, order: order)
    end

    def register_row(line)
      group, category = category_parts(line.category)
      joined = line.category ? (line.category.internal ? line.category.name : "#{group}: #{category}") : ""
      [ quote(line.account), quote(line.flag), quote(line.date.strftime(DATE_FORMATS.fetch(@budget.date_format, "%m/%d/%Y"))),
        quote(guard(line.payee)), quote(joined), quote(group), quote(category), quote(guard(line.memo)),
        money(line.amount.negative? ? -line.amount : 0), money(line.amount.positive? ? line.amount : 0), quote(line.cleared) ].join(",")
    end

    # The internal Inflow: Ready to Assign category is shown as "Inflow" and
    # "Ready to Assign" [unverified split].
    def category_parts(category)
      return [ "", "" ] unless category
      return [ "Inflow", "Ready to Assign" ] if category.internal
      [ category.category_group.name, category.name ]
    end

    def guard(text) = text.present? && text.match?(FORMULA_START) ? "'#{text}" : text

    def quote(text) = "\"#{text.to_s.gsub('"', '""')}\""
    def quote_row(cells) = cells.map { |cell| quote(cell) }.join(",")

    # $10.00 / -$300.00: cents rounded half away from zero [engineering].
    def money(milliunits)
      cents = (milliunits.abs + 5) / 10
      "#{'-' if milliunits.negative? && cents.positive?}$#{cents / 100}.#{format('%02d', cents % 100)}"
    end
end
