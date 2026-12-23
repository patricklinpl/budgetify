# Reads a bank CSV and plans an import into one account. Nothing is written:
# the result says which rows would be new, which would match a transaction the
# user entered by hand or an earlier import, and which would be skipped.
#
# [reference] Source: YNAB's File-Based Import help page
# (https://support.ynab.com/en_us/file-based-import-a-guide-Bkj4Sszyo.md).
# Documented, not observed in the reference app:
# - Columns map to Date, Payee, Memo, Outflow and Inflow. Options: no header
#   row, swap Inflow and Outflow, and include or leave out rows dated before
#   the account start date.
# - Categories and splits are not imported.
# - An imported row matches a manually entered transaction when the amounts are
#   exactly equal and the dates are within ten days of each other.
# - A row with the exact same date and amount as one already imported is
#   skipped according to the guide. For CSV the direct captures take precedence:
#   register/file_import/csv_reimport_duplicates.json shows read-only matches,
#   payees/renaming_rule/import_applies_rule.json shows a deleted row added again.
# [engineering] My choices, not observed or documented: the header names that
# count as each field, the explicit date format (YNAB does not say how it picks
# one, so the caller must name it), reading the account start date from its
# opening balance transaction, matching an exact date and amount on a manual
# transaction as a match (not a skip), the nearest date winning a match and each
# manual transaction matching one row at most, the import id format, and
# counting rows as duplicates of each other only when the file repeats them,
# and reporting an amount with exactly three decimal digits as ambiguous.
# [engineering] A single signed Amount column (positive inflow, negative outflow) is also read.
# Files without a header row still read their columns by position (Date, Payee, Memo,
# Outflow, Inflow); a signed Amount column is found by its header name only.
# [engineering] The user can choose the column for each field (or leave an optional
# field out), which replaces the detected one.
class CsvImport
  FIELDS = %i[date payee memo outflow inflow].freeze
  # Fields the user may choose a column for. Amount is the single signed column.
  OVERRIDE_FIELDS = (FIELDS + [ :amount ]).freeze
  HEADER_NAMES = {
    date: %w[date transactiondate postingdate posteddate],
    payee: %w[payee description name merchant],
    memo: %w[memo notes note reference],
    outflow: %w[outflow debit withdrawal withdrawals paidout],
    inflow: %w[inflow credit deposit deposits paidin],
    amount: %w[amount amt transactionamount]
  }.freeze
  DATE_FORMATS = { iso: "%Y-%m-%d", us: "%m/%d/%Y", eu: "%d/%m/%Y" }.freeze
  DATE_PATTERNS = { iso: %r{\A\d{4}-\d{1,2}-\d{1,2}\z}, us: %r{\A\d{1,2}/\d{1,2}/\d{4}\z}, eu: %r{\A\d{1,2}/\d{1,2}/\d{4}\z} }.freeze
  MATCH_DAYS = 10
  # The caller passes the file text, so the caller bounds its size. A larger
  # text is reported as a problem and not read. [engineering] The cap is my
  # choice (it is not a YNAB limit); read-and-plan holds the whole file in memory.
  MAX_BYTES = 5_000_000
  # [engineering] A plan lists every row on one page, so a file with more rows than
  # this is reported and not read. The cap is my choice, not a YNAB limit.
  MAX_ROWS = 5_000

  # already_imported: a :matched row whose match is the transaction imported before with
  # the same FITID or CSV date and amount. It is shown as matched and writes nothing.
  Row = Struct.new(:line, :date, :payee, :memo, :amount, :import_id, :status, :reason, :matched_transaction, :before_start, :payee_original, :category, :guarded, :fitid, :already_imported, :rule_payee_id, keyword_init: true) do
    # True when confirming writes this row: a new row, or a match to a transaction the user entered.
    def writes? = status == :new || (status == :matched && !already_imported)
  end
  # [engineering] The header BankFileImport gives the column of OFX/QFX transaction ids.
  # It is read only from a converted bank file (bank_file: true), never from a user's CSV.
  FITID_HEADER = "FITID"
  FITID_PREFIX = "FITID:"
  Problem = Struct.new(:line, :message)
  Result = Struct.new(:rows, :problems, :mapping, keyword_init: true) do
    # A match to an earlier import is counted as :already_imported, not :matched.
    def counts = rows.group_by { |r| r.already_imported ? :already_imported : r.status }.transform_values(&:size)
  end

  # bank_file: the text is a QIF, OFX or QFX file converted by BankFileImport. Its FITID
  # column, when present, identifies a row for the already-imported check.
  def self.plan(text, account:, date_format:, amount_format: :point, mapping: nil, no_header: false, swap: false, include_before_start: true, overrides: {}, bank_file: false)
    new(text, account, date_format, mapping, no_header, swap, include_before_start, amount_format, overrides, bank_file).plan
  end

  def initialize(text, account, date_format, mapping, no_header, swap, include_before_start, amount_format = :point, overrides = {}, bank_file = false)
    @bank_file = bank_file
    raise ArgumentError, "amount_format must be :point or :comma" unless %i[point comma].include?(amount_format)
    @amount_format = amount_format
    raise ArgumentError, "date_format must be one of #{DATE_FORMATS.keys.inspect}" unless DATE_FORMATS.key?(date_format)
    @text = text.to_s
    @account = account
    @format = DATE_FORMATS.fetch(date_format)
    @pattern = DATE_PATTERNS.fetch(date_format)
    @mapping = mapping
    @no_header = no_header
    @swap = swap
    @include_before_start = include_before_start
    @overrides = overrides || {}
  end

  def plan
    refusal = unreadable
    return Result.new(rows: [], problems: [ Problem.new(nil, refusal) ], mapping: {}) if refusal
    records, closed = self.class.read(@text.delete_prefix("\uFEFF"))
    unless closed
      return Result.new(rows: [], problems: [ Problem.new(nil, "A quoted cell is never closed, so the rest of the file cannot be read") ], mapping: {})
    end
    if records.size > MAX_ROWS + 1
      return Result.new(rows: [], problems: [ Problem.new(nil, "The file has more than #{MAX_ROWS} rows. Split it into smaller files") ], mapping: {})
    end
    header = @no_header ? nil : records.shift
    mapping = @mapping || detect(header, records.first)
    width = ([ header ] + records).compact.map(&:size).max.to_i
    fitid_index = @bank_file && header ? header.index(FITID_HEADER) : nil
    mapping, refusal = apply_overrides(mapping, width)
    return Result.new(rows: [], problems: [ Problem.new(nil, refusal) ], mapping: mapping) if refusal
    problems = []
    missing = FIELDS.first(1) - mapping.keys
    missing << :amount if !(mapping.key?(:outflow) || mapping.key?(:inflow) || mapping.key?(:amount))
    return Result.new(rows: [], problems: [ Problem.new(nil, "No column found for #{missing.join(', ')}") ], mapping: mapping) if missing.any?

    rows = records.each_with_index.filter_map do |cells, index|
      line = index + (@no_header ? 1 : 2)
      next if cells.all? { |cell| cell.strip.empty? }
      build_row(cells, line, mapping, problems)&.tap { |row| row.fitid = cell(cells, fitid_index) }
    end
    rows = rows.reject(&:before_start) unless @include_before_start
    classify(rows)
    Result.new(rows: rows, problems: problems, mapping: mapping)
  end

  # Minimal CSV reader: quoted cells, doubled quotes, commas and line breaks
  # inside quotes, CRLF or LF line ends.
  def self.records(text) = read(text).first

  # Same as records, plus whether every quote was closed.
  def self.read(text)
    records = []
    row = []
    cell = +""
    quoted = false
    pending = nil # a quote seen inside quotes: closes the cell or is a doubled quote
    after_cr = false
    text.each_char do |c|
      if after_cr
        after_cr = false
        next if c == "\n"
      end
      if pending
        pending = nil
        if c == '"' then cell << '"'; next
        else quoted = false
        end
      end
      if quoted
        if c == '"' then pending = true
        else cell << c
        end
      elsif c == '"' then quoted = true
      elsif c == "," then row << cell; cell = +""
      elsif c == "\n" || c == "\r"
        after_cr = c == "\r"
        row << cell; records << row; row = []; cell = +""
      else cell << c
      end
    end
    quoted = false if pending
    (row << cell; records << row) unless cell.empty? && row.empty?
    [ records, !quoted ]
  end

  # Milliunits from text such as "12.34", "$1,234.5" or "-3". Nil when it is not
  # a plain amount with at most three decimals. A comma is read only as a
  # thousands separator in groups of three digits ("1,234", "12,345.60"); "12,34"
  # is not read, because a decimal comma would be off by a factor of 100.
  def self.milliunits(text)
    t = text.to_s.strip
    sign = t.start_with?("-", "+") ? t.slice!(0) : ""
    cleaned = sign + t.delete_prefix("$")
    cleaned = cleaned.delete(" ")
    plain = cleaned.match?(/\A[+-]?(\d+(\.\d{0,3})?|\.\d{1,3})\z/)
    grouped = cleaned.match?(/\A[+-]?\d{1,3}(,\d{3})+(\.\d{0,3})?\z/)
    return nil unless plain || grouped
    (BigDecimal(cleaned.delete(",")) * 1000).to_i
  end

  private

  def detect(header, first_record)
    mapping = {}
    if header
      header.each_with_index do |name, index|
        key = name.to_s.downcase.gsub(/[^a-z]/, "")
        field = HEADER_NAMES.find { |_, names| names.include?(key) }&.first
        mapping[field] = index if field && !mapping.key?(field)
      end
      # [engineering] A single signed Amount column is used only when the file has no
      # Outflow or Inflow column, so a file with both never has its amounts read twice.
      mapping.delete(:amount) if mapping.key?(:outflow) || mapping.key?(:inflow)
    else
      FIELDS.each_with_index { |field, index| mapping[field] = index if first_record && index < first_record.size }
    end
    mapping
  end

  # [engineering] Column choices made by the user replace what was detected: a column
  # number (0-based here) maps the field to it, :none leaves an optional field out.
  # Date cannot be left out. A column the file does not have, or one column chosen for
  # two fields, is reported and nothing is previewed.
  def apply_overrides(mapping, width)
    return [ mapping, nil ] if @overrides.empty?
    chosen = @overrides.select { |field, _| OVERRIDE_FIELDS.include?(field) }
    mapping = mapping.dup
    split_chosen = chosen.slice(:outflow, :inflow).values.any? { |v| v.is_a?(Integer) }
    if chosen[:amount].is_a?(Integer) && split_chosen
      return [ mapping, "Amount cannot be chosen together with Outflow or Inflow. Choose one way to read amounts" ]
    end
    # Choosing a signed Amount column drops detected Outflow and Inflow, and the reverse.
    if chosen[:amount].is_a?(Integer) && !chosen.slice(:outflow, :inflow).values.any? { |v| v.is_a?(Integer) }
      mapping.delete(:outflow)
      mapping.delete(:inflow)
    elsif chosen.slice(:outflow, :inflow).values.any? { |v| v.is_a?(Integer) } && !chosen[:amount].is_a?(Integer)
      mapping.delete(:amount)
    end
    chosen.each do |field, value|
      if value == :none
        mapping.delete(field) unless field == :date
      else
        return [ mapping, "Column #{value + 1} does not exist: the file has #{width} columns" ] if value >= width
        mapping[field] = value
      end
    end
    # Checked on the final mapping, so a choice that lands on a column another field
    # was detected at is caught too.
    if mapping.values.uniq.size < mapping.size
      return [ mapping, "One column is chosen for more than one field" ]
    end
    [ mapping, nil ]
  end

  def build_row(cells, line, mapping, problems)
    date = parse_date(cells[mapping[:date]])
    unless date
      problems << Problem.new(line, "Date is missing or not in the chosen format")
      return nil
    end
    return build_signed_row(cells, line, mapping, problems, date) if mapping[:amount] && !mapping[:outflow] && !mapping[:inflow]
    outflow = amount_cell(cells, mapping[:outflow], "Outflow", line, problems)
    inflow = amount_cell(cells, mapping[:inflow], "Inflow", line, problems)
    return nil if outflow == :bad || inflow == :bad
    if outflow.nil? && inflow.nil?
      problems << Problem.new(line, "No amount in the Outflow or Inflow cell")
      return nil
    end
    if outflow.to_i.nonzero? && inflow.to_i.nonzero?
      problems << Problem.new(line, "Both Outflow and Inflow have an amount")
      return nil
    end
    amount = inflow.to_i - outflow.to_i
    amount = -amount if @swap
    Row.new(line: line, date: date, payee: guard(cell(cells, mapping[:payee])), memo: guard(cell(cells, mapping[:memo])), amount: amount,
      before_start: start_date && date < start_date, guarded: [ cell(cells, mapping[:payee]), cell(cells, mapping[:memo]) ].any? { |t| formula?(t) })
  end

  # [engineering] One Amount column: positive is an inflow, negative is an outflow, and
  # the swap option flips it. A number in parentheses is reported, as for Outflow.
  def build_signed_row(cells, line, mapping, problems, date)
    text = cells[mapping[:amount]].to_s.strip
    if text.empty?
      problems << Problem.new(line, "No amount in the Amount cell")
      return nil
    end
    sign = text.start_with?("-") ? -1 : 1
    value = amount_cell([ text.sub(/\A[-+]\s*/, "") ], 0, "Amount", line, problems)
    return nil if value == :bad
    amount = sign * value
    amount = -amount if @swap
    Row.new(line: line, date: date, payee: guard(cell(cells, mapping[:payee])), memo: guard(cell(cells, mapping[:memo])), amount: amount,
      before_start: start_date && date < start_date, guarded: [ cell(cells, mapping[:payee]), cell(cells, mapping[:memo]) ].any? { |t| formula?(t) })
  end

  # Outflow and Inflow hold positive amounts. A negative one, or one in
  # parentheses, is reported and not guessed at: its meaning depends on the bank.
  def amount_cell(cells, index, name, line, problems)
    return nil unless index
    text = cells[index].to_s.strip
    return nil if text.empty?
    normalized = @amount_format == :comma ? text.tr(".,", ",.") : text
    value = self.class.milliunits(normalized)
    if value && ambiguous_decimals?(normalized)
      problems << Problem.new(line, "#{name} has three digits after the decimal mark, which may be a thousands separator. Check the amount format")
      return :bad
    end
    if value.nil?
      problems << Problem.new(line, text.match?(/\A\(.*\)\z/) ? "#{name} is in parentheses, which is not read" : "#{name} is not a plain number")
      :bad
    elsif value.negative?
      problems << Problem.new(line, "#{name} is negative, which is not read")
      :bad
    else
      value
    end
  end

  # [engineering] "1.234" is $1.234 with a point decimal and $1,234 with a point
  # thousands separator, and bank files do not carry three decimals, so exactly
  # three digits after the decimal mark are reported and not guessed at. The
  # amount format option settles which reading is meant. The text is already in
  # point form here (a comma format was swapped).
  def ambiguous_decimals?(point_text)
    point_text.match?(/\.\d{3}\z/)
  end

  # The year must have four digits: a two-digit year would parse as year 26.
  def parse_date(text)
    text = text.to_s.strip
    return nil unless text.match?(@pattern)
    Date.strptime(text, @format)
  rescue ArgumentError
    nil
  end

  def unreadable
    return "The file is larger than #{MAX_BYTES} bytes and was not read" if @text.bytesize > MAX_BYTES
    text = @text.encoding == Encoding::UTF_8 ? @text : @text.dup.force_encoding(Encoding::UTF_8)
    return "The file is not valid UTF-8 text" unless text.valid_encoding?
    @text = text
    nil
  end

  # A payee or memo that starts with = + - @ (or a tab or carriage return) is run as a
  # formula by spreadsheet programs. It is stored with a leading apostrophe, the OWASP
  # CSV-injection guidance. [engineering] There is no CSV export today; this keeps the
  # stored text safe if one is added or the data is copied into a spreadsheet.
  FORMULA_START = /\A[=+\-@\t\r]/

  def formula?(text) = text.present? && text.match?(FORMULA_START)

  def guard(text) = formula?(text) ? "'#{text}" : text

  def cell(cells, index)
    index ? cells[index].to_s.strip.presence : nil
  end

  def start_date
    return @start_date if defined?(@start_date)
    @start_date = @account.budget.transactions.where(account_id: @account.id, opening_balance: true, deleted: false).minimum(:date)
  end

  # [reference] YNAB's File-Based Import help page (Why do my transactions have
  # unexpected payees or categories?): "File-Based Import will clean up imported
  # payees"; it "auto-categorizes transactions based on the payee's usual category,
  # but you can change the category"; "edit the transaction's payee to the name you
  # want, and YNAB will automatically remember it and apply it to future imports";
  # clean up and auto-categorization "can't be turned off". It gives no cleanup
  # algorithm and no definition of "usual category". [engineering] Those two are
  # this app's own: see clean_payee and pick_category. Only new rows are changed;
  # a matched row keeps what the user entered. Everything is looked up in a fixed
  # number of queries per 500 distinct texts, not per row.
  LOOKUP_BATCH = 500

  def enrich(rows)
    budget = @account.budget
    # #397 [reference: fixtures/undocumented/register/file_import/csv_import.json, qfx_import.json]
    # A new imported inflow on an on-budget cash account defaults to "Inflow:
    # Ready to Assign" when the payee has no usual category. Outflows do not
    # change. [engineering] An existing payee's usual category wins, and for
    # such an inflow "Inflow: Ready to Assign" competes to be that category.
    inflow_category = @account.inflow_category_option
    named = rows.select { |row| row.payee.present? }
    if named.any?
      first_by_key = named.group_by { |row| NameCheck.key(row.payee) }.transform_values(&:first)
      originals = first_by_key.keys
      remembered = remembered_payees(budget, originals)
      # [engineering] #417 A renaming rule picks the payee before the remembered
      # and the cleaned name. row.payee_original keeps the bank text, so a re-import
      # still matches by FITID or date and amount, never by the payee name.
      matcher = PayeeRenameRule::Matcher.new(budget)
      ruled = originals.to_h { |key| [ key, matcher.payee_for(first_by_key[key].payee) ] }.compact
      names = originals.to_h { |key| [ key, ruled[key]&.name || remembered[key] || clean_payee(first_by_key[key].payee) ] }
      payees_by_key = budget.payees.not_deleted.where(transfer_account_id: nil).order(:id).to_a.group_by { |p| NameCheck.key(p.name) }
      # The same choice as Payee.named: the exact spelling, then the lowest id.
      payees = names.values.uniq.to_h do |name|
        candidates = payees_by_key.fetch(NameCheck.key(name), [])
        [ name, candidates.find { |p| p.name == name } || candidates.first ]
      end
      categories, inflow_categories = usual_categories(budget, (payees.values + ruled.values).compact.uniq, inflow_category)
      named.each do |row|
        row.payee_original = row.payee
        key = NameCheck.key(row.payee)
        name = names.fetch(key)
        payee = ruled[key] || payees[name]
        row.rule_payee_id = ruled[key]&.public_id
        row.payee = payee ? payee.name : name
        row.category = payee && (row.amount.to_i.positive? ? inflow_categories : categories)[payee.id]
      end
    end
    rows.each do |row|
      row.category ||= inflow_category if inflow_category && row.amount.to_i.positive?
    end
  end

  # [engineering] The payee the user ended up with for the same bank text before
  # (the latest such transaction), when that payee still exists.
  def remembered_payees(budget, originals)
    found = {}
    originals.each_slice(LOOKUP_BATCH) do |slice|
      budget.transactions.where(deleted: false).where.not(payee_id: nil).where("name_key(import_payee_name_original) IN (?)", slice)
        .order(id: :desc).includes(:payee).each do |t|
          key = NameCheck.key(t.import_payee_name_original)
          found[key] ||= (t.payee.deleted || t.payee.transfer_account_id ? nil : t.payee.name)
        end
    end
    found.compact
  end

  # [engineering] Cleanup rules, in this order:
  # 1. Squeeze runs of spaces.
  # 2. Drop a store number written with a hash, such as "#3562".
  # 3. Drop trailing digit groups of 5 or more digits (long numeric ids). Shorter
  #    groups stay, so "Studio 360" and "Area 51" are kept.
  # 4. Capitalize the name only when it is all capitals, has no "&", and every word has
  #    5 or more letters ("STARBUCKS COFFEE" becomes "Starbucks Coffee"). Names with a
  #    short word or an "&" ("IKEA", "H&M", "AT&T", "CVS PHARMACY") are left as written.
  # The bank text stays on the transaction as its original import payee.
  def clean_payee(original) = self.class.clean_payee(original)

  def self.clean_payee(original)
    text = original.squish.gsub(/\s*#\s*\d+\b/, "").sub(/(\s+\d{5,})+\z/, "").squish
    return original.squish if text.empty?
    words = text.split
    if text == text.upcase && text.match?(/[A-Z]/) && !text.include?("&") && words.all? { |w| w.gsub(/[^A-Za-z]/, "").size >= 5 }
      text = words.map(&:capitalize).join(" ")
    end
    text
  end

  # [engineering] A payee's usual category is the one used most often on its other live
  # transactions, the latest use winning a tie. A category that is deleted, hidden,
  # in a deleted or hidden group, or a Credit Card Payment category is passed over for
  # the next candidate. Nothing when none qualifies. Returns two maps by payee id: the
  # usual category, and the usual category for an inflow, where inflow_category (when
  # given, #397) is a candidate too under the same ranking.
  def usual_categories(budget, payees, inflow_category)
    result = {}
    inflow_result = {}
    usable = budget.categories.not_deleted.where(hidden: false, payment_account_id: nil)
      .joins(:category_group).where(category_groups: { deleted: false, hidden: false }).index_by(&:id)
    payees.map(&:id).each_slice(LOOKUP_BATCH) do |slice|
      budget.transactions.where(deleted: false, payee_id: slice).where.not(category_id: nil)
        .group(:payee_id, :category_id).pluck(:payee_id, :category_id, Arel.sql("COUNT(*)"), Arel.sql("MAX(date)"))
        .group_by(&:first).each do |payee_id, rows|
          ranked = rows.sort_by { |_, category_id, count, latest| [ -count, -latest.to_s.delete("-").to_i, category_id ] }.map { |row| row[1] }
          best = ranked.find { |id| usable.key?(id) }
          result[payee_id] = usable[best] if best
          best = ranked.find { |id| usable.key?(id) || id == inflow_category&.id }
          inflow_result[payee_id] = usable[best] || inflow_category if best
        end
    end
    [ result, inflow_result ]
  end

  # [reference] Issue #62 IMPORT-OFX-01: reimporting an identical FITID reports Import
  # Matched, with one row and no duplicate debit. Here the row is :matched to the
  # transaction imported before (already_imported) and confirming writes nothing for it.
  # [engineering] A row with a FITID is checked against earlier imports by its FITID only,
  # so two transactions on the same day for the same amount with different FITIDs are
  # both new. When the earlier import is a hidden bank counterpart, the match names the
  # transaction the user entered that it is linked to. An earlier import the user deleted
  # is skipped, as are FITIDs seen earlier in the same file. A row without a FITID (CSV,
  # QIF) keeps the same date and amount rule.
  def classify(rows)
    existing_rows = @account.budget.transactions.where(account_id: @account.id, transfer_account_id: nil).to_a
    existing = existing_rows.group_by(&:amount)
    imported_by_fitid = existing_rows.select { |t| t.import_id&.start_with?(FITID_PREFIX) }.index_by(&:import_id)
    csv_matches = csv_matches_by_id(rows, existing_rows) unless @bank_file
    file_fitids = Set.new
    taken = Set.new
    seen = Hash.new(0)
    rows.each do |row|
      if row.fitid
        row.import_id = "#{FITID_PREFIX}#{row.fitid}"
        if file_fitids.include?(row.import_id)
          row.status = :skipped
          row.reason = "Repeats an earlier row of this file: same FITID (#{row.fitid})"
          next
        end
        if (earlier = imported_by_fitid[row.import_id])
          file_fitids << row.import_id
          match_earlier_import(row, earlier)
          next
        end
        file_fitids << row.import_id
      else
        key = [ row.amount, row.date ]
        seen[key] += 1
        row.import_id = "CSV:#{row.amount}:#{row.date.iso8601}:#{seen[key]}"
        if !@bank_file
          if (earlier = csv_matches[row.import_id])
            match_earlier_import(row, earlier)
            next
          end
        elsif bank_duplicate?(existing.fetch(row.amount, []), row, seen[key])
          row.status = :skipped
          row.reason = "Already imported: same date and amount"
          next
        end
      end
      candidates = existing.fetch(row.amount, [])
      candidate = candidates.select { |t| !t.deleted && t.import_id.blank? && t.matched_transaction_id.nil? && t.cleared != "reconciled" && t.amount == row.amount && !taken.include?(t.id) && (t.date - row.date).abs <= MATCH_DAYS }
        .min_by { |t| [ (t.date - row.date).abs, t.id ] }
      if candidate
        taken << candidate.id
        row.status = :matched
        row.matched_transaction = candidate
        row.reason = "Matches a transaction you entered: same amount, #{(candidate.date - row.date).abs.to_i} day(s) apart"
      else
        row.status = :new
        row.reason = "No matching transaction"
      end
    end
    enrich(rows.select { |r| r.status == :new })
  end

  def bank_duplicate?(candidates, row, occurrence)
    same = candidates.select { |t| t.date == row.date && t.import_id.present? }
    same.any? { |t| t.import_id == row.import_id } || same.size >= occurrence
  end

  # Reserve exact occurrences first. If #1 was deleted and #2 survives, #2
  # must not also consume #1 through the date/amount fallback. Hidden bank
  # counterparts still represent an import linked to a manual transaction.
  def csv_matches_by_id(rows, existing_rows)
    imports = existing_rows.select { |t| t.import_id.present? && (!t.deleted || t.matched_transaction_id || !t.import_id.start_with?("CSV:")) }
      .group_by { |t| [ t.amount, t.date ] }
    matches = {}
    rows.group_by { |row| [ row.amount, row.date ] }.each do |key, group|
      amount, date = key
      ids = group.each_index.map { |i| "CSV:#{amount}:#{date.iso8601}:#{i + 1}" }
      by_id = imports.fetch(key, []).group_by(&:import_id)
      ids.each { |id| matches[id] = by_id[id].shift if by_id.key?(id) }
      remaining = by_id.values.flatten
      ids.each { |id| matches[id] ||= remaining.pop }
    end
    matches
  end

  def match_earlier_import(row, earlier)
    # The typed row may be a transfer, which existing_rows leaves out, so it is read through the link.
    shown = earlier.deleted && earlier.matched_transaction_id ? earlier.matched_transaction : earlier
    criterion = row.fitid ? "same FITID (#{row.fitid})" : "same date and amount"
    if shown.nil? || shown.deleted
      row.status = :skipped
      row.reason = "Already imported and then deleted: #{criterion}"
      return
    end
    row.status = :matched
    row.already_imported = true
    row.matched_transaction = shown
    payee = shown.payee&.name.presence || shown.import_payee_name.presence || "no payee"
    row.reason = "Matches the transaction already imported with the #{criterion}: #{shown.date.iso8601}, #{payee}, #{shown.amount.negative? ? '-' : ''}$#{format('%.2f', shown.amount.abs / 1000.0)}. Nothing is added"
  end
end
