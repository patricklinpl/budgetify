require "test_helper"

# #66 LOAN-08 Slice B: payment execution — interest-first month rule and
# escrow hold. [reference] tags cite the 2026-12-01 capture
# (/tmp/loan08_reference.md); [engineering] tags are uncaptured calls.
class LoanPaymentExecutionTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = @user.budgets.create!(name: "Household")
    @base = "/users/budgets/#{@plan.public_id}"
    group = @plan.category_groups.create!(name: "Wants")
    @cat = group.categories.create!(budget: @plan, name: "Car Cat")
    post "#{@base}/accounts", params: { account: { name: "Car", type: "autoLoan", balance: "9750", rate: "6", payment: "300", pair: "existing", pair_category: @cat.public_id } }
    @loan = @plan.accounts.find_by!(name: "Car")
    # The reference loans existed before the payment month: back-date the
    # opening row to November so December has a month-start balance.
    @loan.transactions.update_all(date: Date.new(2026, 11, 15))
    @cash = @plan.accounts.create!(name: "Cash", type: "cash")
    travel_to Date.new(2026, 12, 1)
  end

  teardown do
    travel_back
    Rails.cache.clear
  end

  def record(amount, loan: @loan, **extra)
    post "#{@base}/accounts/#{loan.public_id}/loan_payment",
      params: { payment: { from_account_id: @cash.public_id, amount: amount, date: Date.current.iso8601, memo: "memo", request_id: SecureRandom.uuid }.merge(extra) }
  end

  def record_interest(amount, loan: @loan)
    post "#{@base}/accounts/#{loan.public_id}/loan_activity",
      params: { activity: { kind: "interest", amount: amount, date: Date.current.iso8601, memo: "interest", request_id: SecureRandom.uuid } }
  end

  test "an unrecorded-interest month holds the estimate from the payment [reference]" do
    record("50")
    assert_response :redirect
    # 9750 @6% -> $48.75 estimated interest; principal moves only $1.25.
    assert_equal(-9_748_750, @loan.reload.balance)
    assert_equal(-50_000, @cash.reload.balance)
    assert_equal(-50_000, @cat.reload.month_categories.sum(:activity))

    estimate = @loan.transactions.not_deleted.find_by!(loan_kind: "interest_estimated")
    assert_equal(-48_750, estimate.amount)
    assert_equal Date.current, estimate.date
    # The loan-side payment inflow is the full $50.
    assert_not_nil @cash.transactions.not_deleted.first.transfer_transaction
    assert_equal 50_000, @cash.transactions.not_deleted.first.transfer_transaction.amount
  end

  # [engineering] an edit re-derives the side rows for the new amount and
  # swaps them inside the edit's Undo step (uncaptured: the reference audit
  # did not exercise Edit Payment on a held-back payment).
  # [engineering] A request id is literal text even if it contains characters
  # SQLite would otherwise interpret as pattern syntax (#260).
  test "side-row lookup treats the request id as literal, not a pattern" do
    mine = @loan.transactions.create!(budget: @plan, loan_kind: "interest_estimated", loan_request_id: "abc%def#interest_estimated",
      amount: -1000, date: Date.current, cleared: "uncleared")
    @loan.transactions.create!(budget: @plan, loan_kind: "interest_estimated", loan_request_id: "abcXdef#interest_estimated",
      amount: -2000, date: Date.current, cleared: "uncleared")
    source = @loan.transactions.new(loan_request_id: "abc%def")
    assert_equal [ mine ], @loan.loan_payment_side_rows_for(source).to_a
  end

  test "side rows belong only to the exact payment id and a valid generation of their kind" do
    row = lambda do |request_id, kind: "interest_estimated", account: @loan, deleted: false|
      account.transactions.create!(budget: @plan, loan_kind: kind, loan_request_id: request_id,
        amount: -1_000, date: Date.current, cleared: "uncleared", deleted: deleted)
    end
    base = row.call("payment-ab#interest_estimated")
    generated = row.call("payment-ab#escrow#g12", kind: "escrow")
    row.call("payment-AB#interest_estimated")
    row.call("payment-ab#interest_estimated_extra")
    row.call("payment-ab#interest_estimated#g")
    row.call("payment-ab#interest_estimated#g2again")
    row.call("payment-ab#interest_estimated#G2")
    row.call("payment-ab#interest_estimated#g5", kind: "escrow")
    row.call("payment-ab#escrow#g2", kind: "escrow", deleted: true)
    row.call("payment-ab#interest_estimated#g3", account: @cash)

    source = @loan.transactions.new(loan_request_id: "payment-ab")
    assert_equal [ base.id, generated.id ], @loan.loan_payment_side_rows_for(source).order(:id).ids
    assert_empty @loan.loan_payment_side_rows_for(@loan.transactions.new)
  end

  test "editing a payment replaces its side rows inside the same Undo step" do
    record("50")
    mirror = @loan.transactions.not_deleted.find_by!(amount: 50_000)
    patch "#{@base}/accounts/#{@loan.public_id}/loan_payments/#{mirror.public_id}",
      params: { payment: { amount: "30", date: Date.current.iso8601, memo: "memo", from_account_id: @cash.public_id } }
    assert_response :redirect
    # $30 covers only $30 of the $48.75 estimate: the new side row is the
    # capped $30 and the old $48.75 row is gone.
    assert_equal(-48_750, @loan.transactions.find_by(loan_kind: "interest_estimated", deleted: true)&.amount)
    assert_equal(-30_000, @loan.transactions.not_deleted.find_by!(loan_kind: "interest_estimated").amount)
    assert_equal(-9_750_000, @loan.reload.balance)
    assert_equal(-30_000, @cash.reload.balance)

    post "#{@base}/undo"
    assert_equal(-9_748_750, @loan.reload.balance)
    assert_equal(-50_000, @cash.reload.balance)
    assert_equal(-48_750, @loan.transactions.not_deleted.find_by!(loan_kind: "interest_estimated").amount)
  end

  # Side rows are owned by the payment editor: the register must not offer
  # the charge editor for them (#260 review: the link 404'd).
  test "side rows carry no register edit link" do
    record("50")
    get "#{@base}/accounts/#{@loan.public_id}/transactions"
    assert_response :success
    side = @loan.transactions.not_deleted.find_by!(loan_kind: "interest_estimated")
    assert_no_match "loan_charges/#{side.public_id}", response.body
    assert_match "Estimated interest", response.body
  end

  # [engineering] a second edit must find the side rows the first edit
  # generated (they carry "#g2" request ids — #260 review).
  test "a second edit replaces the re-generated side rows in one Undo step" do
    record("50")
    mirror = @loan.transactions.not_deleted.find_by!(amount: 50_000)
    url = "#{@base}/accounts/#{@loan.public_id}/loan_payments/#{mirror.public_id}"
    patch url, params: { payment: { amount: "30", date: Date.current.iso8601, memo: "memo", from_account_id: @cash.public_id } }
    assert_response :redirect
    patch url, params: { payment: { amount: "40", date: Date.current.iso8601, memo: "memo", from_account_id: @cash.public_id } }
    assert_response :redirect

    live = @loan.transactions.not_deleted.where(loan_kind: "interest_estimated")
    assert_equal 1, live.count
    assert_equal(-40_000, live.first.amount)
    assert_equal(-9_750_000, @loan.reload.balance)
    assert_equal(-40_000, @cash.reload.balance)

    post "#{@base}/undo"
    assert_equal(-30_000, @loan.transactions.not_deleted.find_by!(loan_kind: "interest_estimated").amount)
    assert_equal(-30_000, @cash.reload.balance)
  end

  # [engineering] delete after an edit must take the re-generated side rows
  # too ("#g2" ids — #260 review).
  test "deleting after an edit takes the re-generated side rows and Undo restores them" do
    record("50")
    mirror = @loan.transactions.not_deleted.find_by!(amount: 50_000)
    url = "#{@base}/accounts/#{@loan.public_id}/loan_payments/#{mirror.public_id}"
    patch url, params: { payment: { amount: "30", date: Date.current.iso8601, memo: "memo", from_account_id: @cash.public_id } }
    assert_response :redirect

    delete url
    assert_response :redirect
    assert_nil @loan.transactions.not_deleted.find_by(loan_kind: "interest_estimated")
    assert_equal(-9_750_000, @loan.reload.balance)
    assert_equal(0, @cash.reload.balance)

    post "#{@base}/undo"
    assert_equal(-30_000, @loan.transactions.not_deleted.find_by!(loan_kind: "interest_estimated").amount)
    assert_equal(-30_000, @cash.reload.balance)
  end

  # [engineering] moving a payment across a month boundary re-derives the
  # estimate against the new month with the moved payment and its replaced
  # side rows backed out of the month-start balance (#260 review): without
  # the back-out the estimate would come out a cent low ($48.74).
  test "a cross-month edit re-derives against the true new month-start balance" do
    @loan.transactions.update_all(date: Date.new(2026, 10, 15))
    travel_to Date.new(2026, 11, 20) do
      record("50")
      assert_equal(-48_750, @loan.transactions.not_deleted.find_by!(loan_kind: "interest_estimated").amount)
    end
    assert_equal(-9_748_750, @loan.reload.balance)

    mirror = @loan.transactions.not_deleted.find_by!(amount: 50_000)
    patch "#{@base}/accounts/#{@loan.public_id}/loan_payments/#{mirror.public_id}",
      params: { payment: { amount: "50", date: Date.current.iso8601, memo: "memo", from_account_id: @cash.public_id } }
    assert_response :redirect

    live = @loan.transactions.not_deleted.where(loan_kind: "interest_estimated")
    assert_equal 1, live.count
    assert_equal Date.current, live.first.date
    assert_equal(-48_750, live.first.amount)
    assert_equal(-9_748_750, @loan.reload.balance)
  end

  test "deleting a payment takes its side rows and Undo restores them" do
    record("50")
    mirror = @loan.transactions.not_deleted.find_by!(amount: 50_000)
    delete "#{@base}/accounts/#{@loan.public_id}/loan_payments/#{mirror.public_id}"
    assert_response :redirect
    assert_equal(-9_750_000, @loan.reload.balance)
    assert_equal(0, @cash.reload.balance)
    assert_nil @loan.transactions.not_deleted.find_by(loan_kind: "interest_estimated")

    post "#{@base}/undo"
    assert_equal(-9_748_750, @loan.reload.balance)
    assert_equal(-50_000, @cash.reload.balance)
    assert_equal(-48_750, @loan.transactions.not_deleted.find_by!(loan_kind: "interest_estimated").amount)
  end

  test "a payment not covering the estimate leaves principal untouched and tracks what is still due [reference]" do
    record("5")
    assert_equal(-9_750_000, @loan.reload.balance)
    assert_equal(-5_000, @loan.transactions.not_deleted.find_by!(loan_kind: "interest_estimated").amount)

    # $43.75 still due of the $48.75 total; a $45 payment covers the rest and
    # only $1.25 reaches principal.
    record("45")
    assert_equal(-9_748_750, @loan.reload.balance)
    assert_equal 2, @loan.transactions.not_deleted.where(loan_kind: "interest_estimated").count
    assert_equal(-48_750, @loan.transactions.not_deleted.where(loan_kind: "interest_estimated").sum(:amount))

    # The estimate is fully covered: a further payment is all principal.
    record("10")
    assert_equal(-9_738_750, @loan.reload.balance)
  end

  test "a mortgage payment holds escrow after the estimate [reference]" do
    post "#{@base}/accounts", params: { account: { name: "Home", type: "mortgage", balance: "1000", rate: "5", payment: "100", pair: "none" } }
    home = @plan.accounts.find_by!(name: "Home")
    home.update!(escrow: 20_000)
    home.transactions.update_all(date: Date.new(2026, 11, 15))

    record("100", loan: home)
    # Principal = 100 - 4.17 estimate - 20.00 escrow = 75.83 exactly.
    assert_equal(-924_170, home.reload.balance)
    assert_equal(-4_170, home.transactions.not_deleted.find_by!(loan_kind: "interest_estimated").amount)
    assert_equal(-20_000, home.transactions.not_deleted.find_by!(loan_kind: "escrow").amount)
  end

  # [reference, captured 2026-12-01 s6] Auto Loan $9,750.00 at 6%, switched to
  # Mortgage with $50.00 escrow (balance folds to $9,800.00), then a $400.00
  # payment on Dec 1 splits into estimated interest $49.00 (on the
  # escrow-INCLUSIVE balance, not $48.75), escrow $50.00 and principal $301.00.
  test "a payment on a switched escrow mortgage splits 49.00 interest, 50.00 escrow, 301.00 principal [reference]" do
    @loan.update!(type: "mortgage", escrow: 50_000)
    @loan.sync_escrow_hold!(50_000)
    assert_equal(-9_800_000, @loan.reload.balance)

    record("400")

    @loan.reload
    assert_equal(-9_499_000, @loan.balance)
    assert_equal(-49_000, @loan.transactions.not_deleted.find_by!(loan_kind: "interest_estimated").amount)
    assert_equal(-50_000, @loan.transactions.not_deleted.find_by!(loan_kind: "escrow").amount)
  end

  # [engineering] the escrow fold is part of the balance only from its own
  # month on: a payment backdated to a month BEFORE the switch estimates on the
  # pre-escrow balance (9,750.00 x 6% / 12 = 48.75).
  test "a payment backdated before the escrow switch estimates on the pre-escrow balance [engineering]" do
    @loan.transactions.update_all(date: Date.new(2026, 10, 15))
    @loan.update!(type: "mortgage", escrow: 50_000)
    @loan.sync_escrow_hold!(50_000)
    assert_equal(-9_800_000, @loan.reload.balance)

    record("300", date: "2026-11-20")

    assert_equal(-48_750, @loan.reload.transactions.not_deleted.find_by!(loan_kind: "interest_estimated").amount)
  end

  test "a recorded-interest month moves the full payment [reference]" do
    record_interest("48.75")
    assert_equal(-9_798_750, @loan.reload.balance)

    record("300")
    assert_equal(-9_498_750, @loan.reload.balance)
    assert_empty @loan.transactions.not_deleted.where(loan_kind: Account::LOAN_PAYMENT_SIDE_KINDS)
  end

  test "recording actual interest supersedes the month's estimated rows [engineering]" do
    record("5")
    assert_equal(-9_750_000, @loan.reload.balance)

    record_interest("48.75")
    # The -$5.00 estimated row is gone (soft-deleted, its effect reversed),
    # the recorded -$48.75 applies: -9,750.00 - 48.75 + 5.00.
    assert_equal(-9_793_750, @loan.reload.balance)
    assert_empty @loan.transactions.not_deleted.where(loan_kind: "interest_estimated")
    assert_equal(-48_750, @loan.transactions.not_deleted.find_by!(loan_kind: "interest").amount)
  end

  test "a zero-rate loan records no estimate but still holds escrow [engineering]" do
    post "#{@base}/accounts", params: { account: { name: "Home", type: "mortgage", balance: "1000", rate: "0", payment: "100", pair: "none" } }
    home = @plan.accounts.find_by!(name: "Home")
    home.update!(escrow: 20_000)
    home.transactions.update_all(date: Date.new(2026, 11, 15))

    record("100", loan: home)
    assert_equal(-920_000, home.reload.balance)
    assert_empty home.transactions.not_deleted.where(loan_kind: "interest_estimated")
    assert_equal(-20_000, home.transactions.not_deleted.find_by!(loan_kind: "escrow").amount)
  end

  test "a replayed request id writes no second set of side rows [engineering]" do
    rid = SecureRandom.uuid
    record("50", request_id: rid)
    record("50", request_id: rid)
    assert_equal 1, @loan.transactions.not_deleted.where(loan_kind: "interest_estimated").count
    assert_equal(-9_748_750, @loan.reload.balance)
    assert_equal(-50_000, @cash.reload.balance)
  end

  test "the payment and its side rows are one Undo step [engineering]" do
    history = UndoHistory.new(user: @user, budget: @plan, session_key: "s1", token: "tok")
    @loan.record_loan_payment!(from_account: @cash, amount: 50_000, date: Date.current, memo: "m", request_id: SecureRandom.uuid, history: history)

    assert_equal 1, history.steps.count
    assert history.can_undo?
    assert_equal "Undid adding the transaction.", history.undo!
    assert_equal(-9_750_000, @loan.reload.balance)
    assert_equal 0, @cash.reload.balance
    assert_empty @loan.transactions.not_deleted.where(loan_kind: Account::LOAN_PAYMENT_SIDE_KINDS)

    assert_equal "Redid adding the transaction.", history.redo!
    assert_equal(-9_748_750, @loan.reload.balance)
    assert_equal(-50_000, @cash.reload.balance)
    assert_equal(-48_750, @loan.transactions.not_deleted.find_by!(loan_kind: "interest_estimated").amount)
  end

  test "side rows do not open in the LOAN-07 charge editor [engineering]" do
    record("50")
    estimate = @loan.transactions.not_deleted.find_by!(loan_kind: "interest_estimated")
    get "#{@base}/accounts/#{@loan.public_id}/loan_charges/#{estimate.public_id}/edit"
    assert_response :not_found
  end
end
