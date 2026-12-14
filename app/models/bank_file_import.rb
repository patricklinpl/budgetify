# Turns a QIF, OFX or QFX bank file into the CSV text that CsvImport already
# plans and commits, so the preview, confirm and undo steps are the same for
# every file type. Nothing is written here.
#
# [reference] Observed in the reference app (issue #62, IMPORT-QIF-01,
# IMPORT-OFX-01, IMPORT-QFX-01, IMPORT-INVALID-01): one simple QIF bank record,
# one simple OFX SGML 1.02 bank statement and the same statement as .qfx each
# preview and import as one row; a QIF record with an invalid date and amount
# previews no transactions. This is one syntax of each, not format completeness.
# [engineering] My choices, not observed: the tags read (QIF D, T, P, M; OFX
# DTPOSTED, TRNAMT, NAME or PAYEE, MEMO, FITID), accepting OFX in SGML or XML form,
# a QIF date read in the date format the caller names, and listing every record
# that cannot be read with its reason instead of dropping it silently (issue #62
# IMPORT-MIXED-01 marks that as a proposal that needs a product decision; the
# reference showed no warning).
# [reference] An OFX/QFX row's FITID identifies it: importing the same FITID again
# adds no row (IMPORT-OFX-01). It is passed on in a FITID column that CsvImport reads
# for bank files only. A QIF record has no such id and keeps CsvImport's same date and
# amount rule.
class BankFileImport
  Result = Struct.new(:csv, :problems, keyword_init: true)

  EXTENSIONS = %w[.qif .ofx .qfx].freeze
  DOUBLE_QUOTE = 34.chr
  DOUBLED_QUOTE = 34.chr * 2

  def self.bank_file?(filename, text)
    EXTENSIONS.include?(File.extname(filename.to_s).downcase) || text.to_s.lstrip.start_with?("!Type", "OFXHEADER", "<OFX") || text.to_s.match?(/<STMTTRN>/i)
  end

  # date_format is :iso, :us or :eu, used for QIF dates only.
  def self.convert(text, filename:, date_format:)
    new(text.to_s.delete_prefix("\uFEFF"), filename, date_format).convert
  end

  def initialize(text, filename, date_format)
    @text = text
    @filename = filename.to_s
    @date_format = date_format
    @problems = []
    @entries = []
  end

  def convert
    if qif?
      read_qif
    else
      read_ofx
    end
    @problems << CsvImport::Problem.new(nil, "No transactions found in the file") if @entries.empty? && @problems.empty?
    Result.new(csv: to_csv, problems: @problems)
  end

  private

  def qif?
    File.extname(@filename).casecmp?(".qif") || @text.lstrip.start_with?("!Type")
  end

  def read_qif
    @text.split(/^\^[ \t]*\r?$/).each_with_index do |block, index|
      lines = block.lines.map(&:chomp).map(&:strip).reject { |l| l.empty? || l.start_with?("!") }
      next if lines.empty?
      fields = lines.each_with_object({}) { |l, h| h[l[0]] ||= l[1..].to_s.strip }
      add("record #{index + 1}", qif_date(fields["D"]), fields["T"] || fields["U"], fields["P"], fields["M"], nil)
    end
  end

  # QIF dates are month/day/year, with an apostrophe before a two-digit year
  # in some exports (11/23'26). The caller's date format decides the order.
  def qif_date(text)
    t = text.to_s.strip.gsub(/\s+/, "")
    t = t.sub(/'(\d{2})\z/, "/20\\1").sub(%r{/(\d{2})\z}, "/20\\1")
    format = CsvImport::DATE_FORMATS.fetch(@date_format, "%m/%d/%Y")
    return nil unless t.match?(CsvImport::DATE_PATTERNS.fetch(@date_format, CsvImport::DATE_PATTERNS[:us]))
    Date.strptime(t, format)
  rescue ArgumentError
    nil
  end

  def read_ofx
    @text.scan(/<STMTTRN>(.*?)(?=<\/STMTTRN>|<STMTTRN>|<\/BANKTRANLIST>|\z)/mi).flatten.each_with_index do |block, index|
      tag = ->(name) { block[/<#{name}>([^<\r\n]*)/i, 1].to_s.strip }
      posted = tag.call("DTPOSTED")[/\A\d{8}/]
      date = posted && (Date.strptime(posted, "%Y%m%d") rescue nil)
      name = tag.call("NAME")
      name = tag.call("PAYEE") if name.empty?
      add("transaction #{index + 1}", date, tag.call("TRNAMT"), unescape(name), unescape(tag.call("MEMO")), unescape(tag.call("FITID")).presence)
    end
  end

  def unescape(text)
    text.to_s.gsub("&amp;", "&").gsub("&lt;", "<").gsub("&gt;", ">").gsub("&quot;", '"').gsub("&apos;", "'")
  end

  def add(label, date, amount_text, payee, memo, fitid)
    amount = CsvImport.milliunits(amount_text)
    reasons = []
    reasons << "the date is missing or not valid" unless date
    reasons << "the amount is missing or not valid" unless amount
    # [engineering] The CSV step reads three decimals as ambiguous, so an amount with more than two is refused here.
    reasons << "the amount has more than two decimals" if amount && (amount % 10).nonzero?
    if reasons.any?
      @problems << CsvImport::Problem.new(nil, "Skipped #{label}: #{reasons.join(' and ')}")
    else
      @entries << [ date, payee.to_s, memo.to_s, amount, fitid ]
    end
  end

  def to_csv
    ids = @entries.any? { |entry| entry.last }
    rows = @entries.map do |date, payee, memo, amount, fitid|
      cells = [ date.iso8601, payee, memo, format("%s%d.%02d", amount.negative? ? "-" : "", amount.abs / 1000, (amount.abs % 1000) / 10) ]
      cells << fitid.to_s if ids
      cells.map { |c| quote(c) }.join(",")
    end
    header = ids ? "Date,Payee,Memo,Amount,#{CsvImport::FITID_HEADER}" : "Date,Payee,Memo,Amount"
    ([ header ] + rows).join("\n") + "\n"
  end

  def quote(cell)
    escaped = cell.to_s.gsub(DOUBLE_QUOTE, DOUBLED_QUOTE)
    [ DOUBLE_QUOTE, escaped, DOUBLE_QUOTE ].join
  end
end
