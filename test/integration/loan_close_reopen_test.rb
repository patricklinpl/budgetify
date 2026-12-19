require "test_helper"

class LoanCloseReopenTest < ActionDispatch::IntegrationTest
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
    @acct = "#{@base}/accounts/#{@loan.public_id}"
    @cash = @plan.accounts.create!(name: "Cash", type: "cash")
    @cash.transactions.create!(budget: @plan, date: Date.current, amount: 500_000, cleared: "cleared", approved: true, payee: @plan.payees.create!(name: "Inflow")).apply_amounts!(+1)
  end

  teardown { Rails.cache.clear }

  def rta
    MonthSerializer.new(@plan.reload, Date.current.beginning_of_month).as_json.fetch(:to_be_budgeted)
  end

  test "closing a loan with a balance zeroes it with one adjustment row [reference]" do
    rta_before = rta
    assert_difference -> { Transaction.count }, +1 do
      post "#{@acct}/close"
    end
    assert_redirected_to "#{@acct}/edit"

    row = @loan.transactions.not_deleted.order(:id).last
    assert_equal Account::ADJUSTMENT_PAYEE_NAME, row.payee.name
    assert_equal 9_750_000, row.amount   # inflow zeroing the owed balance
    assert_equal Date.current, row.date
    assert_equal "cleared", row.cleared
    assert_nil row.loan_kind
    assert_nil row.category_id

    @loan.reload
    assert @loan.closed
    assert_equal 0, @loan.balance
    assert_equal 0, @cat.reload.month_categories.sum(:activity)
    assert_equal rta_before, rta
  end

  test "a closed loan still takes Update Balance and stays closed [reference]" do
    post "#{@acct}/close"
    assert @loan.reload.closed

    get "#{@acct}/edit"
    assert_select "input#adjustment_balance"

    assert_difference -> { Transaction.count }, +1 do
      post "#{@acct}/adjust", params: { adjustment: { balance: "500" } }
    end
    assert_equal(-500_000, @loan.reload.balance)
    assert @loan.closed

    get "#{@acct}/edit"
    assert_select "input#adjustment_balance[value=?]", "$500.00"
  end

  test "the loan progress row carries a chevron [reference]" do
    get "#{@acct}/transactions"
    assert_select "summary.loan-progress__summary .loan-progress__chevron"
  end

  test "closing a zero-balance loan writes nothing [reference]" do
    post "#{@acct}/adjust", params: { adjustment: { balance: "0" } }
    assert_equal 0, @loan.reload.balance

    assert_no_difference -> { Transaction.count } do
      post "#{@acct}/close"
    end
    assert @loan.reload.closed
  end

  test "reopening returns the loan at zero and keeps the adjustment [reference]" do
    post "#{@acct}/close"
    assert @loan.reload.closed

    post "#{@acct}/reopen"
    @loan.reload
    assert_not @loan.closed
    assert_equal 0, @loan.balance
    assert_equal Account::ADJUSTMENT_PAYEE_NAME, @loan.transactions.not_deleted.order(:id).last.payee.name
  end

  # #405: a nonzero on-budget account closes now, but only for the balance
  # its confirmation showed.
  test "closing a nonzero on-budget account without the confirmed balance is refused" do
    assert_no_difference -> { Transaction.count } do
      post "#{@base}/accounts/#{@cash.public_id}/close"
    end
    assert_response :unprocessable_entity
    assert_not @cash.reload.closed
  end

  test "a name-only save on a loan whose paired category was deleted is refused fail-safe [engineering]" do
    @cat.update!(deleted: true)
    patch @acct, params: { account: { name: "Car", note: "" } }
    assert_response :unprocessable_entity
    assert_includes response.body, "Choose a category to pair, or leave the loan unpaired."
    assert_equal "Car", @loan.reload.name
  end

  test "the edit page shows the reference close prompt for a balanced loan" do
    get "#{@acct}/edit"
    assert_response :success
    assert_select "#dlg-close-loan" do
      assert_select ".dialog__body p", text: "Before you can close this account, the balance will have to be zeroed out. An adjustment transaction will be created for $9,750.00."
      assert_select ".dialog__body p .money", text: "$9,750.00", count: 1
      assert_select "button[type=submit]", text: "Adjust Balance & Close", count: 1
    end
  end
end
