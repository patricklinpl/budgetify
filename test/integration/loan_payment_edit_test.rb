require "test_helper"

# #66 LOAN-08: Edit Payment / Delete Payment request-level behavior:
# validation refusals, the ordinary editor's redirect and delete refusal for
# payment mirrors, cross-plan scoping, and the Undo step around a From-account
# move (review: the move must live inside the tracked step).
class LoanPaymentEditTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = @user.budgets.create!(name: "Household")
    @base = "/users/budgets/#{@plan.public_id}"
    group = @plan.category_groups.create!(name: "Wants")
    @cat = group.categories.create!(budget: @plan, name: "Car Cat")
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Car", "type" => "autoLoan", "balance" => -10_000_000 })
    @loan.update!(interest_rate: 6, minimum_payment: 300_000, paired_category: @cat)
    @cash = Account.open!(budget: @plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 1_000_000 })
    @savings = Account.open!(budget: @plan, attributes: { "name" => "Savings", "type" => "savings", "balance" => 2_000_000 })
    @loan.record_loan_payment!(from_account: @cash, amount: 50_000, date: Date.current, memo: "first", request_id: SecureRandom.uuid)
    @mirror = @loan.transactions.find_by!(memo: "first")
    @source = @mirror.transfer_transaction
    @editor = "#{@base}/accounts/#{@loan.public_id}/loan_payments/#{@mirror.public_id}"
  end

  teardown { Rails.cache.clear }

  def patch_payment(params)
    patch @editor, params: { payment: { amount: "50", date: Date.current.iso8601, memo: "first", from_account_id: @cash.public_id }.merge(params) }
  end

  test "edit renders the payment form" do
    get "#{@editor}/edit"
    assert_response :success
    assert_select "input[name='payment[amount]'][value='50.00']"
    assert_select "option[selected]", text: "Cash"
  end

  test "a bad amount is refused and nothing changes" do
    patch_payment(amount: "abc")
    assert_response :unprocessable_entity
    # $50 on $10,000 at 6% is all estimated interest, so principal is unchanged.
    assert_equal(-10_000_000, @loan.reload.balance)
    assert_equal(-50_000, @source.reload.amount)
  end

  test "[engineering] a memo-only edit of a split payment keeps an amount with a fraction of a cent" do
    writer = TransactionWriter.new(@plan)
    source = Transaction.transaction do
      writer.persist_new!(writer.build({ "account_id" => @cash.public_id, "transfer_account_id" => @loan.public_id, "date" => Date.current.iso8601, "amount" => -12_345,
        "subtransactions" => [ { "amount" => -2_345, "category_id" => @cat.public_id }, { "amount" => -10_000, "category_id" => @cat.public_id } ] }))
    end
    editor = "#{@base}/accounts/#{@loan.public_id}/loan_payments/#{source.transfer_transaction.public_id}"
    get "#{editor}/edit"
    shown = css_select("input[name='payment[amount]']").first["value"]
    patch editor, params: { payment: { amount: shown, date: Date.current.iso8601, memo: "noted", from_account_id: @cash.public_id } }
    assert_response :redirect
    assert_equal [ -12_345, "noted" ], source.reload.values_at(:amount, :memo)
    patch editor, params: { payment: { amount: "13", date: Date.current.iso8601, memo: "noted", from_account_id: @cash.public_id } }
    assert_response :unprocessable_entity
    assert_equal(-12_345, source.reload.amount)
  end

  test "a future date is refused and nothing changes" do
    patch_payment(date: (Date.current + 1).iso8601)
    assert_response :unprocessable_entity
    assert_equal Date.current, @source.reload.date
  end

  test "a memo over 200 characters is refused" do
    patch_payment(memo: "x" * 201)
    assert_response :unprocessable_entity
    assert_equal "first", @source.reload.memo
  end

  test "an unknown From account is refused" do
    patch_payment(from_account_id: "bogus")
    assert_response :unprocessable_entity
    assert_equal @cash.id, @source.reload.account_id
  end

  test "the loan itself and a closed account are refused as the source" do
    patch_payment(from_account_id: @loan.public_id)
    assert_response :unprocessable_entity
    @savings.update!(closed: true)
    patch_payment(from_account_id: @savings.public_id)
    assert_response :unprocessable_entity
    assert_equal @cash.id, @source.reload.account_id
  end

  test "a tracking account is refused as the source" do
    tracker = Account.open!(budget: @plan, attributes: { "name" => "House", "type" => "otherAsset", "balance" => 5_000_000 })
    patch_payment(from_account_id: tracker.public_id)
    assert_response :unprocessable_entity
    assert_equal @cash.id, @source.reload.account_id
  end

  test "a non-loan account has no payment editor" do
    get "#{@base}/accounts/#{@cash.public_id}/loan_payments/#{@source.public_id}/edit"
    assert_response :not_found
  end

  test "another plan's ids are a 404" do
    other = users(:two)
    other_plan = other.budgets.create!(name: "Other")
    get "/users/budgets/#{other_plan.public_id}/accounts/#{@loan.public_id}/loan_payments/#{@mirror.public_id}/edit"
    assert_response :not_found
    get "#{@base}/accounts/#{@loan.public_id}/loan_payments/#{@source.public_id}/edit"
    assert_response :not_found
  end

  test "the ordinary editor redirects a loan payment mirror to Edit Payment and refuses its delete" do
    get "#{@base}/accounts/#{@loan.public_id}/transactions/#{@mirror.public_id}/edit"
    assert_redirected_to "#{@editor}/edit"
    delete "#{@base}/accounts/#{@loan.public_id}/transactions/#{@mirror.public_id}"
    assert_response :not_found
    assert_not @mirror.reload.deleted?
  end

  test "a From-account move rides inside the Undo step: one Undo reverts amount, memo and account" do
    patch_payment(amount: "60", memo: "moved", from_account_id: @savings.public_id)
    assert_redirected_to "#{@base}/accounts/#{@loan.public_id}/transactions"
    assert_equal @savings.id, @source.reload.account_id
    assert_equal @savings.id, @mirror.reload.transfer_account_id
    assert_equal(-9_990_000, @loan.reload.balance)
    assert_equal(1_940_000, @savings.reload.balance)

    post "#{@base}/undo"
    assert_equal(-10_000_000, @loan.reload.balance)
    assert_equal(950_000, @cash.reload.balance)
    assert_equal(2_000_000, @savings.reload.balance)
    assert_equal @cash.id, @source.reload.account_id
    assert_equal(-50_000, @source.amount)
    assert_equal "first", @source.memo
    assert_equal @cash.id, @mirror.reload.transfer_account_id

    post "#{@base}/redo"
    assert_equal(-9_990_000, @loan.reload.balance)
    assert_equal(1_940_000, @savings.reload.balance)
    assert_equal @savings.id, @source.reload.account_id
  end

  test "Delete Payment removes the pair and reverses both sides" do
    delete @editor
    assert_redirected_to "#{@base}/accounts/#{@loan.public_id}/transactions"
    assert @mirror.reload.deleted?
    assert @source.reload.deleted?
    assert_equal(-10_000_000, @loan.reload.balance)
    assert_equal(1_000_000, @cash.reload.balance)
    assert_equal 0, @cat.reload.month_categories.sum(:activity)
  end
end
