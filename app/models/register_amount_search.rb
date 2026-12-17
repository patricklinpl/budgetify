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
    query = text.to_s.strip
    query = query.delete(format.currency_symbol.to_s) if format.currency_symbol.present?
    sign = nil
    # A decimal separator of "-" would read as a sign, so it keeps its meaning.
    if format.decimal_separator != "-" && (match = query.strip.match(/\A([+-])\s*(.*)\z/m))
      sign = match[1]
      query = match[2]
    end
    whole, fraction = split_number(query.strip, format)
    return unless whole

    scale = 10**(MAX_FRACTION_DIGITS - fraction.length)
    low = whole.to_i * 1000 + fraction.to_i * scale
    high = low + scale - 1
    return if high > Account::AMOUNT_RANGE.max

    new(low..high, sign)
  end

  def self.split_number(query, format)
    decimal = Regexp.escape(format.decimal_separator.to_s)
    group = Regexp.escape(format.group_separator.to_s)
    grouped = if format.group_separator.blank?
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
