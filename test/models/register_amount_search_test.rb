require "test_helper"

# #416 reading a search query as an amount. Synthetic data only.
class RegisterAmountSearchModelTest < ActiveSupport::TestCase
  AMOUNTS = [ 0, 1_000, 5_000, 12_000, 12_340, 999_000, 1_000_000, 1_234_500, 12_345_000, 123_456_780, 1_234_567_000 ].freeze

  def format(**attrs)
    CurrencyFormat.new(CurrencyFormat.default.storage_json.merge(attrs.stringify_keys))
  end

  def parse(text, **attrs)
    RegisterAmountSearch.parse(text, format(**attrs))
  end

  test "the text the register shows for an amount finds that amount, in every separator the settings page offers" do
    checked = 0
    CurrencyFormat::DECIMAL_SEPARATORS.each do |decimal|
      CurrencyFormat::GROUP_SEPARATORS.each do |group|
        next if group.present? && group == decimal

        CurrencyFormat::GROUP_STYLES.each do |style|
          [ "$", "kr.", "Rs.", "z-a", "€", "-", "+", "5" ].each do |symbol|
            [ true, false ].each do |symbol_first|
              [ 0, 2, 3 ].each do |digits|
                fmt = format(decimal_separator: decimal, group_separator: group, group_style: style, currency_symbol: symbol, symbol_first: symbol_first, decimal_digits: digits)
                AMOUNTS.each do |milliunits|
                  [ milliunits, -milliunits ].each do |signed|
                    next if digits.zero? && milliunits % 1000 != 0
                    next if digits == 2 && milliunits % 10 != 0

                    shown = fmt.format_milliunits(signed)
                    found = RegisterAmountSearch.parse(shown, fmt)
                    assert found, "#{shown.inspect} (#{fmt.storage_json.slice('decimal_separator', 'group_separator', 'group_style', 'currency_symbol', 'symbol_first', 'decimal_digits')}) is not read"
                    assert found.range.cover?(milliunits), "#{shown.inspect} reads as #{found.range}, not #{milliunits}"
                    (signed.negative? ? assert_equal("-", found.sign, shown) : assert_nil(found.sign, shown))
                    checked += 1
                  end
                end
              end
            end
          end
        end
      end
    end
    assert_operator checked, :>, 1000
  end

  test "a symbol with a dot or a dash is removed as a whole and never changes the number" do
    assert_equal 12_340..12_349, parse("12.34", currency_symbol: "Rs.").range
    assert_equal 1_234_500..1_234_500, parse("1,234.500", currency_symbol: "Rs.").range
    assert_equal 12_000..12_999, parse("kr. 12", currency_symbol: "kr.", decimal_separator: ",", group_separator: ".").range
    assert_equal 1_234_000..1_234_999, parse("1.234", currency_symbol: "kr.", decimal_separator: ",", group_separator: ".").range
    assert_equal 5_000..5_999, parse("z-a5", currency_symbol: "z-a").range
    assert_equal 5_000..5_999, parse("5z-a", currency_symbol: "z-a").range
    assert_equal "-", parse("-z-a5", currency_symbol: "z-a").sign
  end

  test "[engineering] a symbol that is a sign or a digit keeps every reading of the text" do
    assert_equal [ [ 5_550..5_559, nil ], [ 5_550..5_559, "-" ] ], parse("-5.55", currency_symbol: "-").readings
    assert_equal [ 5_550..5_559, "-" ], parse("--5.55", currency_symbol: "-").readings.first
    assert_includes parse("5", currency_symbol: "5").readings, [ 5_000..5_999, nil ]
    assert_includes parse("50.00", currency_symbol: "5").readings, [ 50_000..50_009, nil ]
    assert_equal [ 5_550..5_559, nil ], parse("5.555", currency_symbol: "5", symbol_first: false).readings.first
    assert_equal 1, parse("-$5.55").readings.size
  end

  test "the symbol may stand before or after the number, and on either side of a sign" do
    [ "$5", "$ 5", "5$", "5 $", "-$5", "$-5", "- $ 5", "$ -5", "-5$" ].each { |query| assert parse(query), query }
    assert_equal "-", parse("$-5").sign
    assert_equal "-", parse("-$5").sign
    assert_equal "+", parse("+$5").sign
    assert_equal "-", parse("-5$").sign
    assert_nil parse("5$").sign
  end

  test "a symbol inside the number or a doubled symbol is not an amount" do
    assert_nil parse("1$2")
    assert_nil parse("$$5")
    assert_nil parse("5$$")
    assert_nil parse("$5$")
    assert_nil parse("1kr.2", currency_symbol: "kr.")
  end

  test "a space and a no-break space are group separators when the plan groups with a space" do
    fmt = { group_separator: " ", decimal_separator: "," }
    assert_equal 1_234_500..1_234_509, parse("1 234,50", **fmt).range
    assert_equal 1_234_500..1_234_509, parse("1\u00a0234,50", **fmt).range
    assert_equal 1_234_500..1_234_509, parse("1\u202f234,50", **fmt).range
    assert_nil parse("1 23,50", **fmt)
    assert_equal 1_234_000..1_234_999, parse("1 234", **fmt).range
  end

  test "a plan with no group separator reads plain digits only" do
    assert_equal 1_234_000..1_234_999, parse("1234", group_separator: "").range
    assert_nil parse("1,234", group_separator: "")
  end

  test "signs are read when the decimal sign is a dash" do
    fmt = { decimal_separator: "-" }
    assert_equal "-", parse("-12-34", **fmt).sign
    assert_equal "+", parse("+12-34", **fmt).sign
    assert_equal 12_340..12_349, parse("-12-34", **fmt).range
    assert_nil parse("12-34", **fmt).sign
    assert_equal "-", parse("-12", **fmt).sign
    assert_equal 12_000..12_999, parse("-12", **fmt).range
    assert_equal "-", parse("-$12-34", **fmt).sign
  end

  test "text that is not one amount is not read" do
    assert_nil parse("coffee")
    assert_nil parse("")
    assert_nil parse("12.34.56")
    assert_nil parse("99999999999999999999999")
  end
end
