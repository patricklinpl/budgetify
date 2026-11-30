require "test_helper"

class LoanActivityTest < ActionDispatch::IntegrationTest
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

  def record(kind, amount, headers: {}, **extra)
    post "#{@base}/accounts/#{@loan.public_id}/loan_activity", headers: headers,
      params: { activity: { kind: kind, amount: amount, date: Date.current.iso8601, memo: "m-#{kind}", request_id: SecureRandom.uuid }.merge(extra) }
  end

  test "interest, fee and credit change only the loan balance [reference]" do
    rta = MonthSerializer.new(@plan.reload, Date.current.beginning_of_month).as_json.fetch(:to_be_budgeted)
    record("interest", "50")
    record("fee", "20")
    record("credit", "10")
    assert_equal(-10_060_000, @loan.reload.balance)
    assert_equal 0, @cat.reload.month_categories.sum(:activity)
    assert_equal rta, (MonthSerializer.new(@plan.reload, Date.current.beginning_of_month).as_json.fetch(:to_be_budgeted))
    rows = @loan.transactions.not_deleted.where.not(loan_kind: nil).order(:id)
    assert_equal %w[interest fee credit], rows.map(&:loan_kind)
    assert_equal [ "m-interest", "m-fee", "m-credit" ], rows.map(&:memo)
    assert rows.all? { |r| r.category_id.nil? }
  end

  test "a replayed request id writes once" do
    id = SecureRandom.uuid
    2.times { record("fee", "20", request_id: id) }
    assert_equal(-10_020_000, @loan.reload.balance)
    assert_equal 1, @loan.transactions.where(loan_request_id: id).count
  end

  test "refuses bad input and writes nothing" do
    [ [ "fee", "0" ], [ "fee", "-5" ], [ "fee", "abc" ], [ "bogus", "5" ] ].each do |kind, amount|
      record(kind, amount)
      assert_response :unprocessable_entity
    end
    record("fee", "5", date: (Date.current + 1).iso8601)
    assert_response :unprocessable_entity
    record("fee", "5", date: "nope")
    assert_response :unprocessable_entity
    assert_equal(-10_000_000, @loan.reload.balance)
  end

  test "non-loan account and another plan's loan are refused" do
    post "#{@base}/accounts/#{@cash.public_id}/loan_activity", params: { activity: { kind: "fee", amount: "5", date: Date.current.iso8601 } }
    assert_response :unprocessable_entity
    assert_equal 0, @cash.reload.balance
    other = users(:two).budgets.create!(name: "Other")
    oa = other.accounts.create!(name: "OL", type: "autoLoan")
    post "#{@base}/accounts/#{oa.public_id}/loan_activity", params: { activity: { kind: "fee", amount: "5", date: Date.current.iso8601 } }
    assert_response :not_found
    post "/users/budgets/#{other.public_id}/accounts/#{oa.public_id}/loan_activity", params: { activity: { kind: "fee", amount: "5", date: Date.current.iso8601 } }
    assert_response :not_found
  end

  test "Undo and Redo restore the loan balance for each recorded activity" do
    turbo = { "X-Turbo-Request-Id" => "t1" }
    record("fee", "20", headers: turbo)
    record("credit", "5", headers: turbo)
    assert_equal(-10_015_000, @loan.reload.balance)
    post "#{@base}/undo", headers: turbo
    assert_equal(-10_020_000, @loan.reload.balance)
    post "#{@base}/undo", headers: turbo
    assert_equal(-10_000_000, @loan.reload.balance)
    post "#{@base}/redo", headers: turbo
    assert_equal(-10_020_000, @loan.reload.balance)
    assert_equal 0, @cat.reload.month_categories.sum(:activity)
  end

  test "closed loan is refused" do
    @loan.update!(closed: true)
    record("fee", "5")
    assert_response :unprocessable_entity
  end

  test "edit page shows the form only for a loan" do
    get "#{@base}/accounts/#{@loan.public_id}/edit"
    assert_select "#loan-activity select#activity_kind option", 3
    get "#{@base}/accounts/#{@cash.public_id}/edit"
    assert_select "#loan-activity", 0
  end
end
