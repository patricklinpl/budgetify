require "test_helper"

class LoanPaymentTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = @user.budgets.create!(name: "Household")
    @base = "/users/budgets/#{@plan.public_id}"
    group = @plan.category_groups.create!(name: "Wants")
    @cat = group.categories.create!(budget: @plan, name: "Car Cat")
    post "#{@base}/accounts", params: { account: { name: "Car", type: "autoLoan", balance: "10000", rate: "6", payment: "300", pair: "existing", pair_category: @cat.public_id } }
    @loan = @plan.accounts.find_by!(name: "Car")
    @cash = @plan.accounts.create!(name: "Cash", type: "cash")
  end

  teardown { Rails.cache.clear }

  def record(amount, headers: {}, **extra)
    post "#{@base}/accounts/#{@loan.public_id}/loan_payment", headers: headers,
      params: { payment: { from_account_id: @cash.public_id, amount: amount, date: Date.current.iso8601, memo: "memo", request_id: SecureRandom.uuid }.merge(extra) }
  end

  test "a payment moves the full amount and writes the paired rows [reference]" do
    rta = MonthSerializer.new(@plan.reload, Date.current.beginning_of_month).as_json.fetch(:to_be_budgeted)
    record("300")
    # [reference, observed 2026-11-30] the payment moves the FULL amount out
    # of the source. [reference, captured 2026-12-02] the loan side holds
    # back the month's estimated interest: $300 on $10,000 at 6% leaves
    # 10,000 - 300 + 50.00 = 9,750. (The Nov 30 capture read a full-amount
    # drop because that loan had a recorded interest in the month, which
    # suppresses the estimate; it was not the opening date.)
    assert_equal(-9_750_000, @loan.reload.balance)
    assert_equal(-300_000, @cash.reload.balance)
    # [reference] the source row carries the paired category; its Activity
    # and Available go negative; Ready to Assign does not move.
    assert_equal(-300_000, @cat.reload.month_categories.sum(:activity))
    assert_equal rta, MonthSerializer.new(@plan.reload, Date.current.beginning_of_month).as_json.fetch(:to_be_budgeted)

    source = @cash.transactions.not_deleted.first
    # [reference] payee "Payment: <loan name>", memo kept, cleared, outflow.
    assert_equal "Payment: Car", source.payee.name
    assert_equal @cat.id, source.category_id
    assert_equal "memo", source.memo
    assert_equal(-300_000, source.amount)
    assert_equal "cleared", source.cleared
    assert_equal @loan.id, source.transfer_account_id
    mirror = source.transfer_transaction
    assert_not_nil mirror
    assert_equal 300_000, mirror.amount
    assert_equal @loan.id, mirror.account_id
    assert_nil mirror.category_id
    assert_equal @cash.transfer_payee.id, mirror.payee_id
  end

  test "the loan edit page offers the payment form only for open loans" do
    get "#{@base}/accounts/#{@loan.public_id}/edit"
    assert_select "#loan-payment"
    get "#{@base}/accounts/#{@cash.public_id}/edit"
    assert_select "#loan-payment", count: 0
  end

  test "a replayed request id writes once" do
    id = SecureRandom.uuid
    2.times { record("300", request_id: id) }
    assert_equal(-9_750_000, @loan.reload.balance)
    assert_equal(-300_000, @cash.reload.balance)
    assert_equal 1, @cash.transactions.where(loan_request_id: id).count
  end

  test "refuses bad input and writes nothing" do
    [ "0", "-5", "abc" ].each do |amount|
      record(amount)
      assert_response :unprocessable_entity
    end
    record("300", date: (Date.current + 1).iso8601)
    assert_response :unprocessable_entity
    record("300", date: "nope")
    assert_response :unprocessable_entity
    record("300", from_account_id: "bogus")
    assert_response :unprocessable_entity
    assert_equal(-10_000_000, @loan.reload.balance)
    assert_equal 0, @cash.reload.balance
  end

  test "refuses an invalid source account and writes nothing" do
    tracking = @plan.accounts.create!(name: "Track", type: "otherAsset")
    record("300", from_account_id: tracking.public_id)
    assert_response :unprocessable_entity
    record("300", from_account_id: @loan.public_id)
    assert_response :unprocessable_entity
    @cash.update!(closed: true)
    record("300")
    assert_response :unprocessable_entity
    assert_equal(-10_000_000, @loan.reload.balance)
    assert_equal 0, @cash.reload.balance
  end

  test "Undo and Redo remove and restore the payment pair" do
    turbo = { "X-Turbo-Request-Id" => "t1" }
    record("300", headers: turbo)
    assert_equal(-9_750_000, @loan.reload.balance)
    assert_equal(-300_000, @cash.reload.balance)
    assert_equal(-300_000, @cat.reload.month_categories.sum(:activity))
    assert_equal 2, @plan.transactions.not_deleted.where(transfer_account_id: [ @loan.id, @cash.id ]).count
    post "#{@base}/undo", headers: turbo
    assert_equal(-10_000_000, @loan.reload.balance)
    assert_equal 0, @cash.reload.balance
    assert_equal 0, @cat.reload.month_categories.sum(:activity)
    assert_equal 0, @plan.transactions.not_deleted.where(transfer_account_id: [ @loan.id, @cash.id ]).count
    post "#{@base}/redo", headers: turbo
    assert_equal(-9_750_000, @loan.reload.balance)
    assert_equal(-300_000, @cash.reload.balance)
    assert_equal(-300_000, @cat.reload.month_categories.sum(:activity))
    assert_equal 2, @plan.transactions.not_deleted.where(transfer_account_id: [ @loan.id, @cash.id ]).count
  end

  test "a resubmission after Undo is a no-op; a fresh request id records again" do
    turbo = { "X-Turbo-Request-Id" => "t1" }
    id = SecureRandom.uuid
    record("300", headers: turbo, request_id: id)
    post "#{@base}/undo", headers: turbo
    assert_equal(-10_000_000, @loan.reload.balance)
    # The consumed id is a no-op even after Undo: a stale or duplicate POST
    # must not resurrect the undone payment, and the deleted row keeps the id
    # as its audit trail.
    record("300", headers: turbo, request_id: id)
    assert_equal(-10_000_000, @loan.reload.balance)
    assert_equal 0, @cash.reload.balance
    assert_equal 0, @cash.transactions.not_deleted.where(loan_request_id: id).count
    assert_equal 1, @cash.transactions.where(loan_request_id: id).count
    # A deliberate re-record arrives under the form's fresh request id.
    record("300", headers: turbo)
    assert_equal(-9_750_000, @loan.reload.balance)
    assert_equal(-300_000, @cash.reload.balance)
  end

  test "a refused source rolls back with no partial write" do
    record("300")
    @cash.update!(closed: true)
    rows = @plan.transactions.not_deleted.count
    payees = @plan.payees.not_deleted.count
    record("300")
    assert_response :unprocessable_entity
    assert_equal(-9_750_000, @loan.reload.balance)
    assert_equal(-300_000, @cash.reload.balance)
    assert_equal(-300_000, @cat.reload.month_categories.sum(:activity))
    assert_equal rows, @plan.transactions.not_deleted.count
    assert_equal payees, @plan.payees.not_deleted.count
  end

  test "non-loan account is refused" do
    post "#{@base}/accounts/#{@cash.public_id}/loan_payment", params: { payment: { from_account_id: @cash.public_id, amount: "5", date: Date.current.iso8601 } }
    assert_response :unprocessable_entity
    assert_equal 0, @cash.reload.balance
  end
end
