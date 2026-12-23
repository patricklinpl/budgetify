require "test_helper"
require_relative "../test_helpers/ledger_invariants"

# #457 What the v1 API does with a split, from SaveTransactionWithOptionalFields
# in the vendored spec [reference]:
#
# - an existing split's date and amount cannot change, a different one is
#   ignored; its category cannot change; updating its subtransactions is an
#   error;
# - splits are not allowed on tracking accounts or on transfers between
#   on-budget accounts; a transfer to a tracking account can be a split.
#
# [engineering] A loan counts as a tracking account (it is outside the budget,
# as the category rules already treat it). A split payment into a loan is
# allowed and keeps the loan's estimated-interest rows (see the loan tests).
# Rows stored before this stay readable and editable in their other fields.
class SplitRulesApiTest < ActionDispatch::IntegrationTest
  include LedgerInvariants

  setup do
    Rails.cache.clear
    @user = User.create!(email_address: "split-rules@example.test", password: "password123")
    @token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    @plan = PlanLifecycle.create_plan(@user, name: "Split rules")
    @checking = open("Checking", "checking", 1_000_000)
    @savings = open("Savings", "savings", 500_000)
    @card = open("Card", "creditCard", 0)
    @card2 = open("Second card", "creditCard", 0)
    @house = open("House", "otherAsset", 300_000)
    @loan = open("Car loan", "autoLoan", -500_000, "interest_rate" => 5)
    group = @plan.category_groups.create!(name: "Everyday")
    @groceries = group.categories.create!(budget: @plan, name: "Groceries")
    @dining = group.categories.create!(budget: @plan, name: "Dining")
    @today = Date.current
  end

  teardown { Rails.cache.clear }

  def open(name, type, balance, extra = {})
    Account.open!(budget: @plan, attributes: { "name" => name, "type" => type, "balance" => balance }.merge(extra))
  end

  def headers = { "Authorization" => "Bearer #{@token}" }
  def base = "/v1/plans/#{@plan.public_id}/transactions"
  def writer = TransactionWriter.new(@plan.reload)

  def lines(*amounts, category: @groceries)
    amounts.map { |amount| { "amount" => amount, "category_id" => category.public_id } }
  end

  # Stored the way the writer saves it, with no v1 rules: what the web editors
  # and older versions wrote.
  def stored_split(account, amount, entries, target: nil)
    attributes = { "account_id" => account.public_id, "date" => @today.iso8601, "amount" => amount, "subtransactions" => entries }
    attributes["transfer_account_id"] = target.public_id if target
    Transaction.transaction { writer.persist_new!(writer.build(attributes)) }
  end

  def activity(category) = category.month_categories.find_by(month: @today.beginning_of_month)&.activity.to_i

  def put_row(row, attributes)
    put "#{base}/#{row.public_id}", params: { transaction: attributes }, headers: headers, as: :json
  end

  def patch_rows(*entries)
    patch base, params: { transactions: entries }, headers: headers, as: :json
  end

  def balances = @plan.accounts.reload.order(:id).pluck(:id, :balance, :cleared_balance, :uncleared_balance)
  def error_detail = response.parsed_body.dig("error", "detail")

  def nested_split_state
    [ @plan.transactions.order(:id).map(&:attributes), SubTransaction.where(parent_transaction: @plan.transactions).order(:id).map(&:attributes),
      balances, @plan.payees.order(:id).map(&:attributes), MonthCategory.where(category: @plan.categories).order(:id).map(&:attributes),
      Budget.find(@plan.id).server_knowledge, @user.reload.server_knowledge, UndoStep.where(budget: @plan).count ]
  end

  # ---- an existing split: date, amount, category ----

  test "PUT on an existing split ignores another date and amount, saves the other fields and answers with the stored values" do
    split = stored_split(@checking, -10_000, lines(-6_000, -4_000))
    before = balances
    put_row(split, date: (@today - 3).iso8601, amount: -99_000, memo: "kept", payee_name: "Market")

    assert_response :ok
    data = response.parsed_body.dig("data", "transaction")
    assert_equal [ -10_000, @today.iso8601, "kept", "Market" ], data.values_at("amount", "date", "memo", "payee_name")
    split.reload
    assert_equal [ -10_000, @today, "kept" ], [ split.amount, split.date, split.memo ]
    assert_equal(-10_000, split.sub_transactions.sum(:amount))
    assert_equal before, balances, "no money moved"
    assert_equal(-10_000, activity(@groceries))
    assert_ledger_consistent(@plan)
  end

  test "PATCH on an existing split ignores another date and amount, saves the other fields and answers with the stored values" do
    split = stored_split(@checking, -10_000, lines(-6_000, -4_000))
    before = balances
    patch_rows(id: split.public_id, date: (@today - 3).iso8601, amount: 5_000, memo: "bulk", approved: true)

    assert_response :ok
    data = response.parsed_body.dig("data", "transactions").sole
    assert_equal [ -10_000, @today.iso8601, "bulk", true ], data.values_at("amount", "date", "memo", "approved")
    assert_equal before, balances
    assert_equal(-10_000, activity(@groceries))
    assert_ledger_consistent(@plan)
  end

  test "a category sent for an existing split is ignored, by PUT and by PATCH" do
    split = stored_split(@checking, -10_000, lines(-6_000, -4_000))
    put_row(split, category_id: @dining.public_id, memo: "one")
    assert_response :ok
    patch_rows(id: split.public_id, category_id: @dining.public_id, memo: "two")
    assert_response :ok
    assert_nil split.reload.category_id
    assert_equal "two", split.memo
    assert_equal(-10_000, activity(@groceries))
    assert_equal 0, activity(@dining)
    assert_ledger_consistent(@plan)
  end

  test "the same date and amount with other fields is as if they were not sent" do
    split = stored_split(@checking, -10_000, lines(-6_000, -4_000))
    put_row(split, date: @today.iso8601, amount: -10_000, memo: "same")
    assert_response :ok
    assert_equal "same", split.reload.memo
    assert_ledger_consistent(@plan)
  end

  # ---- an existing split: subtransactions ----

  test "PUT with subtransactions on an existing split is a 400 in the normal format and nothing is written" do
    split = stored_split(@checking, -10_000, lines(-6_000, -4_000))
    before = [ balances, split.reload.attributes, split.sub_transactions.order(:id).pluck(:id, :amount) ]
    [ lines(-5_000, -5_000), [] ].each do |entries|
      put_row(split, memo: "no", subtransactions: entries)
      assert_response :bad_request
      assert_equal "bad_request", response.parsed_body.dig("error", "name")
      assert_equal TransactionWriter::SPLIT_LINES_LOCKED, error_detail
    end
    assert_equal before, [ balances, split.reload.attributes, split.sub_transactions.order(:id).pluck(:id, :amount) ]
  end

  test "PATCH with subtransactions on an existing split fails the whole request, the other entries too" do
    split = stored_split(@checking, -10_000, lines(-6_000, -4_000))
    plain = @plan.transactions.find(Transaction.transaction { writer.persist_new!(writer.build("account_id" => @checking.public_id, "date" => @today.iso8601, "amount" => -1_000)) }.id)
    before = [ balances, split.reload.memo, plain.reload.memo ]
    patch_rows({ id: plain.public_id, memo: "first" }, { id: split.public_id, subtransactions: lines(-5_000, -5_000) })

    assert_response :bad_request
    assert_equal TransactionWriter::SPLIT_LINES_LOCKED, error_detail
    assert_equal before, [ balances, split.reload.memo, plain.reload.memo ]
  end

  test "null subtransactions on an existing split is not an update of them" do
    split = stored_split(@checking, -10_000, lines(-6_000, -4_000))
    put_row(split, memo: "fine", subtransactions: nil)
    assert_response :ok
    assert_equal "fine", split.reload.memo
    assert_equal 2, split.sub_transactions.count
  end

  # ---- a split that is not allowed ----

  test "creating a split in a tracking account or a loan is a 400, single and bulk, and nothing is written" do
    [ @house, @loan ].each do |account|
      body = { account_id: account.public_id, date: @today.iso8601, amount: -10_000, subtransactions: lines(-6_000, -4_000) }
      before = [ balances, @plan.transactions.count ]
      post base, params: { transaction: body }, headers: headers, as: :json
      assert_response :bad_request
      assert_equal TransactionWriter::SPLIT_ON_TRACKING, error_detail
      post base, params: { transactions: [ body ] }, headers: headers, as: :json
      assert_response :bad_request
      assert_equal before, [ balances, @plan.transactions.count ]
    end
  end

  test "creating a split on a transfer between two on-budget accounts is a 400, single and bulk, and nothing is written" do
    [ [ @checking, @savings ], [ @card, @card2 ], [ @checking, @card ], [ @card, @checking ] ].each do |from, to|
      body = { account_id: from.public_id, date: @today.iso8601, amount: -10_000, payee_id: to.transfer_payee.public_id, subtransactions: [ { amount: -6_000 }, { amount: -4_000 } ] }
      before = [ balances, @plan.transactions.count ]
      post base, params: { transaction: body }, headers: headers, as: :json
      assert_response :bad_request, "#{from.name} to #{to.name}"
      assert_equal TransactionWriter::SPLIT_ON_BUDGET_TRANSFER, error_detail
      post base, params: { transactions: [ body.merge(payee_id: nil, transfer_account_id: to.public_id) ] }, headers: headers, as: :json
      assert_response :bad_request
      assert_equal before, [ balances, @plan.transactions.count ]
    end
  end

  test "a new tracking transfer rejects a split line with its own transfer" do
    before = nested_split_state
    entry = { account_id: @checking.public_id, date: @today.iso8601, amount: -10_000,
      payee_id: @house.transfer_payee.public_id }
    category_line = lines(-4_000).sole.merge("payee_name" => "Synthetic unused merchant")
    by_payee = entry.merge(subtransactions: [ category_line, { amount: -6_000, payee_id: @savings.transfer_payee.public_id } ])
    by_account = entry.merge(subtransactions: [ { amount: -6_000, transfer_account_id: @savings.public_id }, *lines(-4_000) ])
    [ { transaction: by_payee }, { transactions: [ by_payee ] }, { transactions: [ by_account ] } ].each do |body|
      post base, params: body, headers: headers, as: :json
      assert_response :bad_request
      assert_match(/tracking.*split.*transfer line/i, error_detail)
      assert_equal before, nested_split_state
    end
  end

  test "an existing cash split transfer line prevents attaching a tracking transfer to its parent" do
    row = stored_split(@checking, -10_000, [ { "amount" => -6_000, "transfer_account_id" => @savings.public_id }, *lines(-4_000) ])
    assert_equal @savings, row.sub_transactions.find_by!(transfer_account: @savings).transfer_transaction.account
    assert_ledger_consistent(@plan)
    before = nested_split_state

    put_row(row, payee_id: @house.transfer_payee.public_id)
    assert_response :bad_request
    assert_match(/tracking.*split.*transfer line/i, error_detail)
    assert_equal before, nested_split_state

    patch_rows(id: row.public_id, transfer_account_id: @house.public_id)
    assert_response :bad_request
    assert_match(/tracking.*split.*transfer line/i, error_detail)
    assert_equal before, nested_split_state
  end

  test "replacing an existing tracking transfer with a split containing a transfer line is atomic on refusal" do
    row = Transaction.transaction do
      writer.persist_new!(writer.build("account_id" => @checking.public_id, "date" => @today.iso8601,
        "amount" => -10_000, "transfer_account_id" => @house.public_id, "category_id" => @groceries.public_id))
    end
    before = nested_split_state
    put_row(row, subtransactions: [ { amount: -6_000, payee_id: @savings.transfer_payee.public_id }, *lines(-4_000) ])
    assert_response :bad_request
    assert_match(/tracking.*split.*transfer line/i, error_detail)
    assert_equal before, nested_split_state
  end

  test "an atomic editor replacement can remove the transfer line and attach a tracking transfer" do
    row = stored_split(@checking, -10_000, [ { "amount" => -6_000, "transfer_account_id" => @savings.public_id }, *lines(-4_000) ])
    old_pair = row.sub_transactions.find_by!(transfer_account: @savings).transfer_transaction
    Transaction.transaction do
      writer.update!(row, { "transfer_account_id" => @house.public_id, "subtransactions" => lines(-10_000) }, rebuild_subs: true)
    end

    assert old_pair.reload.deleted?
    assert_equal @house, row.reload.transfer_transaction.account
    assert_equal [ 990_000, 500_000, 310_000 ], [ @checking, @savings, @house ].map { |account| account.reload.balance }
    assert_equal(-10_000, activity(@groceries))
    assert_ledger_consistent(@plan)
  end

  test "a split on a transfer from an on-budget account to a tracking account is allowed, single and bulk" do
    body = { account_id: @checking.public_id, date: @today.iso8601, amount: -10_000, payee_id: @house.transfer_payee.public_id, subtransactions: lines(-6_000, -4_000) }
    post base, params: { transaction: body }, headers: headers, as: :json
    assert_response :created
    post base, params: { transactions: [ body.merge(amount: -2_000, subtransactions: lines(-1_500, -500, category: @dining)) ] }, headers: headers, as: :json
    assert_response :created

    assert_equal(-12_000, @checking.reload.balance - 1_000_000)
    assert_equal 312_000, @house.reload.balance
    assert_equal(-10_000, activity(@groceries))
    assert_equal(-2_000, activity(@dining))
    assert_ledger_consistent(@plan)
  end

  test "a split payment into a loan keeps the loan's estimated-interest rows" do
    body = { account_id: @checking.public_id, date: @today.iso8601, amount: -50_000, payee_id: @loan.transfer_payee.public_id, subtransactions: lines(-30_000, -20_000) }
    post base, params: { transaction: body }, headers: headers, as: :json
    assert_response :created
    interest = @loan.transactions.not_deleted.where(loan_kind: "interest_estimated")
    assert_equal 1, interest.count, "the payment holds back the month's interest once"
    assert_equal(-50_000, @checking.reload.balance - 1_000_000)
    assert_equal @loan.transactions.not_deleted.sum(:amount), @loan.reload.balance
    assert_equal(-50_000, activity(@groceries))
    assert_ledger_consistent(@plan)
  end

  test "a plain row turned into a split by PUT follows the same rules" do
    plain = ->(account, **extra) { Transaction.transaction { writer.persist_new!(writer.build({ "account_id" => account.public_id, "date" => @today.iso8601, "amount" => -10_000 }.merge(extra.stringify_keys))) } }
    refused = [
      [ plain.(@house), TransactionWriter::SPLIT_ON_TRACKING ],
      [ plain.(@checking, payee_id: @savings.transfer_payee.public_id), TransactionWriter::SPLIT_ON_BUDGET_TRANSFER ],
      [ plain.(@card, transfer_account_id: @card2.public_id), TransactionWriter::SPLIT_ON_BUDGET_TRANSFER ]
    ]
    refused.each do |row, message|
      before = [ balances, row.reload.attributes ]
      put_row(row, subtransactions: [ { amount: -6_000 }, { amount: -4_000 } ])
      assert_response :bad_request
      assert_equal message, error_detail
      assert_equal before, [ balances, row.reload.attributes ]
      assert_equal 0, row.sub_transactions.count
    end

    ok = plain.(@checking)
    put_row(ok, subtransactions: lines(-6_000, -4_000))
    assert_response :ok
    assert_equal 2, ok.reload.sub_transactions.count
    to_tracking = plain.(@checking, payee_id: @house.transfer_payee.public_id)
    put_row(to_tracking, subtransactions: lines(-6_000, -4_000, category: @dining))
    assert_response :ok
    assert_ledger_consistent(@plan)
  end

  test "an existing split turned into a transfer between on-budget accounts is a 400, by PUT and by PATCH" do
    split = stored_split(@checking, -10_000, lines(-6_000, -4_000))
    to_tracking = stored_split(@checking, -20_000, lines(-12_000, -8_000), target: @house)
    [ { payee_id: @savings.transfer_payee.public_id }, { transfer_account_id: @savings.public_id }, { transfer_account_id: @card.public_id } ].each do |change|
      [ split, to_tracking ].each do |row|
        before = [ balances, row.reload.attributes, activity(@groceries) ]
        put_row(row, change.merge(memo: "no"))
        assert_response :bad_request, change.inspect
        assert_equal TransactionWriter::SPLIT_ON_BUDGET_TRANSFER, error_detail
        patch_rows(change.merge(id: row.public_id, memo: "no"))
        assert_response :bad_request
        assert_equal before, [ balances, row.reload.attributes, activity(@groceries) ]
      end
    end
    # A tracking account is still a fine target.
    put_row(split, transfer_account_id: @house.public_id)
    assert_response :ok
    assert_equal @house.id, split.reload.transfer_account_id
    assert_ledger_consistent(@plan)
  end

  # ---- rows stored earlier ----

  test "rows stored earlier stay readable and can be edited in their other fields" do
    in_tracking = stored_split(@house, -10_000, lines(-6_000, -4_000))
    on_budget_transfer = stored_split(@checking, -20_000, lines(-12_000, -8_000), target: @savings)
    card_transfer = stored_split(@card, -30_000, lines(-30_000), target: @card2)
    off = stored_split(@checking, -40_000, lines(-25_000, -15_000))
    off.sub_transactions.last.update_columns(amount: -10_000) # lines -35.00 against a row of -40.00
    off_balance = off.sub_transactions.sum(:amount)

    [ in_tracking, on_budget_transfer, card_transfer, off ].each do |row|
      get "#{base}/#{row.public_id}", headers: headers
      assert_response :ok
      put_row(row, memo: "put", amount: row.amount + 7_000, date: (@today - 2).iso8601)
      assert_response :ok, "PUT #{row.public_id}"
      patch_rows(id: row.public_id, memo: "patch", flag_color: "blue")
      assert_response :ok
      row.reload
      assert_equal [ "patch", @today ], [ row.memo, row.date ]
    end
    assert_equal(-40_000, off.reload.amount)
    assert_equal off_balance, off.sub_transactions.sum(:amount), "the lines are left as they were"
    assert_equal [ off.public_id ], Transaction.where(budget_id: @plan.id).unbalanced_splits.map(&:public_id)
  end

  test "an existing split can be deleted through v1" do
    split = stored_split(@checking, -10_000, lines(-6_000, -4_000))
    delete "#{base}/#{split.public_id}", headers: headers
    assert_response :ok
    assert_equal 0, activity(@groceries)
    assert_ledger_consistent(@plan)
  end

  # ---- the writer: the total of a row and its lines ----

  test "the writer refuses a new amount for a split without new lines, for every caller" do
    split = stored_split(@card, -50_000, [ { "amount" => -30_000 }, { "amount" => -20_000 } ], target: @card2)
    before = [ balances, split.reload.attributes, split.sub_transactions.order(:id).pluck(:amount) ]
    error = assert_raises(TransactionWriter::Invalid) { Transaction.transaction { writer.update!(split, { "amount" => -25_000 }, rebuild_subs: true) } }
    assert_equal TransactionWriter::SUB_TOTAL, error.message
    assert_raises(TransactionWriter::Invalid) { Transaction.transaction { writer.update!(split, { "amount" => -25_000 }, rebuild_subs: false) } }
    assert_equal before, [ balances, split.reload.attributes, split.sub_transactions.order(:id).pluck(:amount) ]
  end

  test "the writer accepts an amount that equals the lines' sum, and new lines that add up" do
    split = stored_split(@checking, -10_000, lines(-6_000, -4_000))
    split.update_columns(amount: -9_000) # stored off: the lines say -100.00
    Transaction.transaction { writer.update!(split, { "amount" => -10_000 }, rebuild_subs: true) }
    assert_equal(-10_000, split.reload.amount)
    Transaction.transaction { writer.update!(split, { "amount" => -8_000, "subtransactions" => lines(-5_000, -3_000) }, rebuild_subs: true) }
    assert_equal(-8_000, split.reload.sub_transactions.sum(:amount))
    assert_equal(-8_000, activity(@groceries))
  end

  test "an edit that does not touch the amount of a split that was off is not refused" do
    split = stored_split(@checking, -10_000, lines(-6_000, -4_000))
    split.update_columns(amount: -9_000)
    Transaction.transaction { writer.update!(split, { "memo" => "still editable", "amount" => -9_000 }, rebuild_subs: true) }
    assert_equal "still editable", split.reload.memo
  end

  # --- a payee_name that names a transfer payee ---

  test "[reference] a split with the payee_name of an on-budget transfer payee is a 400, on create and update" do
    names = [ "Transfer : Savings", "TRANSFER : SAVINGS", "  Transfer : Savings " ]
    plain = stored_split(@checking, -30_000, lines(-10_000, -20_000))
    to_house = stored_split(@checking, -40_000, lines(-40_000), target: @house)
    before = [ @plan.transactions.not_deleted.count, balances, activity(@groceries) ]
    names.each do |name|
      [ { "payee_name" => name }, { "payee_name" => name, "payee_id" => nil } ].each do |payee|
        [ plain, to_house ].each do |row|
          put_row(row, payee)
          assert_response :bad_request
          patch_rows({ "id" => row.public_id }.merge(payee))
          assert_response :bad_request
        end
        entry = { "account_id" => @checking.public_id, "date" => @today.iso8601, "amount" => -5_000, "subtransactions" => lines(-5_000) }.merge(payee)
        post base, params: { transaction: entry }, headers: headers, as: :json
        assert_response :bad_request
        post base, params: { transactions: [ entry ] }, headers: headers, as: :json
        assert_response :bad_request
      end
    end
    assert_equal before, [ @plan.transactions.not_deleted.count, balances, activity(@groceries) ]
    assert_equal @house, to_house.reload.transfer_account
  end

  test "[engineering] a payee_id wins over a payee_name, and an ordinary name is saved" do
    row = stored_split(@checking, -30_000, lines(-30_000))
    shop = @plan.payees.create!(name: "Corner Shop")
    put_row(row, "payee_id" => shop.public_id, "payee_name" => "Transfer : Savings")
    assert_response :success
    assert_equal shop, row.reload.payee
    put_row(row, "payee_name" => "Market")
    assert_response :success
    assert_equal "Market", row.reload.payee.name
  end

  test "[engineering] a split stored on a tracking account can be unlinked" do
    row = stored_split(@house, -30_000, [ { "amount" => -30_000 } ], target: @checking)
    put_row(row, "payee_id" => nil)
    assert_response :success
    assert_nil row.reload.transfer_account
  end

  test "[engineering] counterparts kept by a refused update are not deleted by the next one on the same writer" do
    one = stored_split(@checking, -20_000, [ { "amount" => -20_000, "transfer_account_id" => @savings.public_id } ])
    counterpart = one.sub_transactions.first.transfer_transaction
    other = stored_split(@checking, -10_000, lines(-10_000))
    shared = writer
    assert_raises(TransactionWriter::Invalid) do
      Transaction.transaction(requires_new: true) do
        shared.update!(one, { "amount" => -20_000, "subtransactions" => [ { "amount" => -20_000, "transfer_account_id" => "missing" } ] }, rebuild_subs: true)
      end
    end
    Transaction.transaction { shared.update!(other, { "memo" => "later" }, rebuild_subs: false) }
    assert_not counterpart.reload.deleted
    assert_ledger_consistent(@plan)
  end
end
