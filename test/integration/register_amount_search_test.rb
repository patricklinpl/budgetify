require "test_helper"

# #416 register search by amount. Synthetic data only.
class RegisterAmountSearchTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(email_address: "amount-search@example.com", password: "password123")
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Amount plan")
    @checking = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 0 })
    @savings = Account.open!(budget: @plan, attributes: { "name" => "Savings", "type" => "savings", "balance" => 0 })
    group = @plan.category_groups.create!(name: "Needs")
    @groceries = group.categories.create!(budget: @plan, name: "Groceries")
    @writer = TransactionWriter.new(@plan)
    put(-40_000, "Alpha Shop")
    put(40_000, "Salary Co", category: nil)
    put(-1_234_500, "Bravo Shop")
    put(-12_340, "Charlie Shop")
    put(-12_300, "Delta Shop")
    put(-12_990, "Echo Shop")
    put(-13_000, "Foxtrot Shop")
    put(-7_000, "Golf Shop", memo: "40")
    put(-90_000, "Hotel Stay", category: nil, lines: [ { "amount" => -55_000, "category_id" => @groceries.public_id }, { "amount" => -35_000, "category_id" => @groceries.public_id } ])
    put(-77_000, "Savings Only", account: @savings)
    put(-21_000, "India Shop")
  end

  def put(amount, payee, memo: "", category: :default, account: @checking, lines: nil)
    attrs = { "account_id" => account.public_id, "date" => Date.current.iso8601, "amount" => amount, "payee_name" => payee, "memo" => memo, "cleared" => "uncleared" }
    attrs["category_id"] = (category == :default ? @groceries : category)&.public_id unless lines
    attrs["subtransactions"] = lines if lines
    @writer.persist_new!(@writer.build(attrs.compact))
  end

  def search(query, account: @checking)
    get users_budget_account_transactions_path(@plan.public_id, account.public_id, q: query)
    assert_response :success
    names = [ "Alpha", "Salary", "Bravo", "Charlie", "Delta", "Echo", "Foxtrot", "Golf", "Hotel", "Savings Only", "India" ]
    names.select { |name| css_select("tbody").any? { |tbody| tbody.text.include?(name) } }
  end

  test "[reference] 40 shows the 40.00 outflow and no other row of 10 to 60, and the memo 40 still matches" do
    assert_equal %w[Alpha Salary Golf], search("40")
  end

  test "[engineering] signs choose outflows or inflows" do
    assert_equal %w[Alpha], search("-40").grep_v(/Golf/)
    assert_equal %w[Salary], search("+40")
    assert_equal %w[Alpha Salary], search("$40") # the memo "40" is a text match only
    assert_equal %w[Alpha Salary], search(" $40 ")
  end

  test "[engineering] it matches to the precision typed" do
    assert_equal %w[Charlie Delta Echo], search("12")
    assert_equal %w[Charlie Delta], search("12.3")
    assert_equal %w[Charlie], search("12.34")
    assert_empty search("12.341")
  end

  test "[engineering] grouped and plain thousands both work" do
    assert_equal %w[Bravo], search("1,234.50")
    assert_equal %w[Bravo], search("1234.5")
    assert_equal %w[Bravo], search("$1,234.50 ")
  end

  test "[engineering] a split is listed by its own amount or by a live line" do
    assert_equal %w[Hotel], search("90")
    assert_equal %w[Hotel], search("55")
    assert_equal %w[Hotel], search("35.00")
    assert_empty search("-55").grep_v(/Hotel/)
    @checking.transactions.find_by!(payee: @plan.payees.find_by!(name: "Hotel Stay")).sub_transactions.find_by!(amount: -35_000).update!(deleted: true)
    assert_empty search("35")
  end

  test "[engineering] text that is not one amount, or is too large, finds nothing and raises nothing" do
    assert_empty search("12.34.56")
    assert_empty search("%")
    assert_empty search("99999999999999999999999")
    assert_empty search("1,23,4")
    assert_empty search("no such thing")
  end

  test "[engineering] another account's row is not listed" do
    assert_equal [ "Savings Only" ], search("77", account: @savings)
    assert_empty search("77", account: @checking)
  end

  test "[engineering] a plan with a comma decimal sign reads its own format and plain digits" do
    @plan.update!(currency_format: CurrencyFormat.default.storage_json.merge("iso_code" => "EUR", "decimal_separator" => ",", "group_separator" => ".", "currency_symbol" => "€", "symbol_first" => false))
    assert_equal %w[Bravo], search("1.234,50")
    assert_equal %w[Charlie Delta], search("12,3")
    assert_equal %w[Alpha Salary], search("40€")
    assert_equal %w[Charlie], search("12.34")
  end

  test "[engineering] a plan with kr. and a space as group separator finds the text the register shows" do
    @plan.update!(currency_format: CurrencyFormat.default.storage_json.merge("iso_code" => "SEK", "decimal_separator" => ",", "group_separator" => " ", "currency_symbol" => "kr.", "symbol_first" => false))
    assert_equal %w[Bravo], search("1 234,50")
    assert_equal %w[Bravo], search("1\u00a0234,50")
    assert_equal %w[Bravo], search("-1 234,50kr.")
    assert_equal %w[Bravo], search("1 234,50 kr.")
    assert_equal %w[Charlie], search("12,34")
    assert_equal %w[Charlie Delta], search("12,3")
    assert_equal %w[Alpha Salary], search("40kr.")
    assert_equal %w[Alpha], search("-40").grep_v(/Golf/)
    assert_empty search("1kr.2")
  end

  test "[engineering] the register's own text for a row finds that row" do
    @plan.update!(currency_format: CurrencyFormat.default.storage_json.merge("decimal_separator" => ",", "group_separator" => " ", "currency_symbol" => "kr.", "symbol_first" => false))
    fmt = @plan.reload.currency_format
    get users_budget_account_transactions_path(@plan.public_id, @checking.public_id)
    shown = fmt.format_milliunits(1_234_500) # the Outflow column shows the amount without its sign
    assert css_select("td.data-table__money").any? { |cell| cell.text.include?(shown) }, "the register does not print #{shown}"
    assert_equal %w[Bravo], search(shown)
  end

  test "[engineering] a dash decimal sign still takes a sign" do
    @plan.update!(currency_format: CurrencyFormat.default.storage_json.merge("decimal_separator" => "-", "group_separator" => ","))
    assert_equal %w[Charlie], search("12-34")
    assert_equal %w[Charlie], search("-12-34")
    assert_empty search("+12-34")
  end

  test "[engineering] a NUL character in the query raises nothing" do
    assert_equal %w[Alpha Salary Golf], search("4\u00000")
    assert_equal %w[Alpha], search("Alp\u0000ha")
  end

  test "[engineering] the search field fits its text and describes what is searched" do
    get users_budget_account_transactions_path(@plan.public_id, @checking.public_id)
    field = css_select("input[name=q]").first
    assert_equal "Payee, memo, category, amount", field["placeholder"]
    hint = css_select("##{field['aria-describedby']}").first
    assert_match(/payee, flag, memo, category and amount/i, hint.text)
  end

  test "[engineering] searching changes no data and no balance" do
    balances = [ @checking, @savings ].map { |a| a.reload.attributes.slice("balance", "cleared_balance", "uncleared_balance") }
    rows = Transaction.order(:id).pluck(:id, :amount, :updated_at)
    steps = UndoStep.count
    %w[40 -12.34 1,234.50 99999999999999999999999].each { |query| search(query) }
    assert_equal balances, [ @checking, @savings ].map { |a| a.reload.attributes.slice("balance", "cleared_balance", "uncleared_balance") }
    assert_equal rows, Transaction.order(:id).pluck(:id, :amount, :updated_at)
    assert_equal steps, UndoStep.count
  end
end
