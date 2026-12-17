# Reads a register search query as an amount (#416). [engineering] The whole
# query, once the plan's currency symbol, an optional sign and spaces at the
# ends are removed, must be one number in the plan's number format (a plain
# "1234.5" is accepted too). It matches to the precision typed: "12" is
# 12.000 to 12.999, "12.3" is 12.300 to 12.399, "12.34" is 12.340 to 12.349
# in milliunits. Without a sign both outflows and inflows match.
class RegisterAmountSearch
  MAX_FRACTION_DIGITS = 3

  attr_reader :range, :sign

  # Returns nil when the query is not an amount, or is too large to be stored.
  def self.parse(text, format)
    query = text.to_s.tr("\u00a0\u202f", "  ").strip
    # A decimal separator of "-" would read as a sign: a sign is tried first and,
    # when what follows is not a number, the query is read without one.
    attempts = format.decimal_separator == "-" ? [ true, false ] : [ true ]
    attempts.each do |with_sign|
      sign, body = strip_affixes(query, format.currency_symbol.to_s, with_sign)
      whole, fraction = split_number(body, format)
      next unless whole

      scale = 10**(MAX_FRACTION_DIGITS - fraction.length)
      low = whole.to_i * 1000 + fraction.to_i * scale
      high = low + scale - 1
      return if high > Account::AMOUNT_RANGE.max

      return new(low..high, sign)
    end
    nil
  end

  # The currency symbol is removed as a whole, only at the start or the end,
  # and a sign may stand on either side of a leading symbol. Returns [sign, rest].
  def self.strip_affixes(query, symbol, with_sign)
    sign = nil
    take_sign = lambda do
      if with_sign && sign.nil? && (match = query.match(/\A([+-])\s*(.*)\z/m))
        sign = match[1]
        query = match[2].strip
      end
    end
    take_sign.call
    if symbol.present?
      before = query
      query = query.delete_prefix(symbol).strip
      prefixed = query != before
    end
    take_sign.call
    query = query.delete_suffix(symbol).strip if symbol.present? && !prefixed
    [ sign, query ]
  end
  private_class_method :strip_affixes

  def self.split_number(query, format)
    decimal = Regexp.escape(format.decimal_separator.to_s)
    group = Regexp.escape(format.group_separator.to_s)
    grouped = if format.group_separator.to_s.empty?
      "\\d+"
    elsif format.group_style == "indian"
      "(?:\\d+|\\d{1,2}(?:#{group}\\d{2})*#{group}\\d{3})"
    else
      "(?:\\d+|\\d{1,3}(?:#{group}\\d{3})+)"
    end
    match = query.match(/\A(?:(#{grouped})(?:#{decimal}(\d{1,#{MAX_FRACTION_DIGITS}}))?|#{decimal}(\d{1,#{MAX_FRACTION_DIGITS}}))\z/) ||
      query.match(/\A(\d+)(?:\.(\d{1,#{MAX_FRACTION_DIGITS}}))?\z/)
    return unless match

    whole = (match[1] || "0").delete(format.group_separator.to_s)
    [ whole, match[2] || match[3] || "" ]
  end
  private_class_method :split_number

  def initialize(range, sign)
    @range = range
    @sign = sign
  end

  # A SQL condition on a signed milliunit column.
  def condition(column)
    outflow = column.between(-range.end..-range.begin)
    inflow = column.between(range)
    case sign
    when "-" then outflow
    when "+" then inflow
    else outflow.or(inflow)
    end
  end
end
