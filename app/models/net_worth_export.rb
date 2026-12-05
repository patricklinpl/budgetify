# Reflect > Net Worth export (#312): one CSV with one row per account and a
# final Net Worth row. Shapes are [reference] from the YNAB capture on issue
# #312 (https://github.com/patricklinpl/budgetify/issues/312#issuecomment-7432225585)
# unless marked [unverified] or [engineering].
#
# [reference] UTF-8, CRLF line endings. Header "Account" then one "Mon YYYY"
# column per month in range, oldest first. Text quoted, numbers plain with two
# decimals and a minus sign, no dollar sign (0.00, 45.00, -278.21). One row per
# account, then a final "Net Worth" row. A closed account has blank cells (not
# 0.00) for months before it had data, then 0.00.
#
# [engineering] the file is budgetify-reflect-net-worth-YYYY-MM-DD.csv with the
# brand substituted, as in #308; the reference name is ynab-reflect-net-worth-
# YYYY-MM-DD.csv. The account row order is creation order; the captured order
# (tracking asset, credit card, cash accounts, loan, closed account) matches it
# but the rule is [unverified]. No trailing newline, matching the other Reflect
# exports. How the reference export reacts to filters is [unverified]; this one
# follows the page's range and account selection.
class NetWorthExport
  def initialize(report, budget, accounts, now: Time.current)
    @report = report
    @budget = budget
    @accounts = accounts
    @now = now
  end

  def filename = "budgetify-reflect-net-worth-#{@now.strftime('%Y-%m-%d')}.csv" # [engineering] brand in the name

  def csv
    series = @report.net_worth_by_account_month(@accounts)
    firsts = @report.first_data_months(@accounts)
    rows = [ quote_row([ "Account", *month_labels ]) ]
    @accounts.each do |account|
      first = firsts[account.id]
      cells = months.map { |month| (first && month < first) ? "" : plain(series[account][month]) }
      rows << ([ quote(account.name) ] + cells).join(",")
    end
    rows << ([ quote("Net Worth") ] + months.map { |month| plain(@accounts.sum { |account| series[account][month] }) }).join(",")
    rows.join("\r\n")
  end

  private
    def months
      @months ||= (0...@report.months).map { |offset| @report.start_month.next_month(offset) }
    end

    def month_labels = months.map { |month| month.strftime("%b %Y") }

    def quote(text) = "\"#{text.to_s.gsub('"', '""')}\""
    def quote_row(cells) = cells.map { |cell| quote(cell) }.join(",")

    # Plain two-decimal number with a minus sign, no dollar sign [reference].
    def plain(value)
      cents = ReportQuery::Rounding.cents(value)
      "#{'-' if cents.negative?}#{cents.abs / 100}.#{format('%02d', cents.abs % 100)}"
    end
end
