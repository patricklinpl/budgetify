require "test_helper"

# #66 LOAN-MORTGAGE-01 (T): add an unlinked Mortgage with an escrow amount.
# Acceptance (issue #66): "Add unlinked Mortgage debt1000/APR5/minimum100.
# Choose Yes escrow20, Skip optional category pairing. Saved
# dashboard1000/5%/minimum100/escrow20/payoffDec2027, unpaired Get Started
# prompt. RTA and budget money unchanged. Edit Account retains escrow20 and
# loan type. Opening-only Delete Account removes immediately, returns All
# Accounts, original loan9750 retained."
# [reference] the escrow question and the payment-minus-escrow amortization
# come from the audit and YNAB's own bundle; the payoff date Dec 2027 is the
# audit's oracle point. Synthetic fixtures only.
class LoanMortgageTest < ActionDispatch::IntegrationTest
  setup do
    travel_to Date.new(2026, 11, 30)
    Rails.cache.clear
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = @user.budgets.create!(name: "Household")
    @base = "/users/budgets/#{@plan.public_id}"
    @car = Account.open!(budget: @plan, attributes: { "name" => "Car", "type" => "autoLoan", "balance" => -9_750_000,
      "interest_rate" => 6, "minimum_payment" => 300_000 })
  end

  teardown do
    Rails.cache.clear
    travel_back
  end

  def ready_to_assign
    MonthSerializer.new(@plan, Date.current.beginning_of_month).as_json.fetch(:to_be_budgeted)
  end

  def mortgage_params(overrides = {})
    { name: "Home", type: "mortgage", balance: "1000", rate: "5", payment: "100",
      escrow_choice: "yes", escrow: "20", pair: "none" }.merge(overrides)
  end

  test "mortgage setup with escrow stores the debt, the loan fields and leaves Ready to Assign alone" do
    before = ready_to_assign
    assert_difference [ -> { @plan.accounts.count }, -> { Transaction.count } ], 1 do
      post "#{@base}/accounts", params: { account: mortgage_params }
    end
    home = @plan.accounts.find_by!(name: "Home")
    assert_redirected_to "#{@base}?account=#{home.public_id}"
    assert_equal [ -1_000_000, -1_000_000, 0 ], [ home.balance, home.cleared_balance, home.uncleared_balance ]
    assert_equal [ 5, 100_000, 20_000 ], [ home.interest_rate, home.minimum_payment, home.escrow ]
    assert_equal [ "mortgage", false, nil ], [ home.type, home.on_budget, home.paired_category_id ]
    assert_equal [ -1_000_000, "cleared", nil ], home.transactions.sole.then { |r| [ r.amount, r.cleared, r.category_id ] }
    assert_equal before, ready_to_assign
    assert_equal(-9_750_000, @car.reload.balance)
  end

  test "the saved mortgage shows its fields and the escrow-aware payoff date" do
    post "#{@base}/accounts", params: { account: mortgage_params }
    home = @plan.accounts.find_by!(name: "Home")

    get "#{@base}/accounts/#{home.public_id}/edit"
    assert_response :success
    assert_select "section#loan-simulator" do
      assert_select "p", text: /\$100\.00 Required Minimum Payment/
      assert_select "p", text: /\$20\.00 Monthly Escrow Payment/
      # 1000 @ 5% amortized at 100 - 20 = 80 pays off in 13 payments from
      # Dec 2026, landing Dec 2027 (audit oracle).
      assert_select "p", text: /Payoff Date.*Dec 2027/m
      assert_select "p", text: /13.*payments remaining/
    end
    # Unpaired loan prompt (YNAB's Get Started equivalent).
    assert_select "p", text: "This loan has no paired category, so it cannot hold a debt payment target."
  end

  test "declining escrow stores none" do
    post "#{@base}/accounts", params: { account: mortgage_params(escrow_choice: "no", escrow: "") }
    assert_nil @plan.accounts.find_by!(name: "Home").escrow
  end

  test "escrow Yes without a valid amount is refused and nothing is written" do
    [ { escrow: "" }, { escrow: "abc" }, { escrow: "-5" }, { escrow_choice: "bogus" } ].each do |overrides|
      assert_no_difference [ -> { @plan.accounts.count }, -> { Transaction.count } ] do
        post "#{@base}/accounts", params: { account: mortgage_params(overrides) }
      end
      assert_response :unprocessable_entity, overrides.inspect
    end
    post "#{@base}/accounts", params: { account: mortgage_params(escrow: "") }
    assert_select ".plan-settings__errors", /monthly escrow amount/
  end

  test "edit retains the escrow amount and the loan type" do
    post "#{@base}/accounts", params: { account: mortgage_params }
    home = @plan.accounts.find_by!(name: "Home")

    patch "#{@base}/accounts/#{home.public_id}", params: { account: { name: "Home Sweet Home", note: "fixed" } }
    assert_redirected_to "#{@base}?account=#{home.public_id}"
    home.reload
    assert_equal [ "Home Sweet Home", "mortgage", 20_000, 5, 100_000 ],
      [ home.name, home.type, home.escrow, home.interest_rate, home.minimum_payment ]

    get "#{@base}/accounts/#{home.public_id}/edit"
    assert_select "p", text: /\$20\.00 Monthly Escrow Payment/
  end

  test "an opening-only mortgage deletes immediately and returns to All Accounts" do
    post "#{@base}/accounts", params: { account: mortgage_params }
    home = @plan.accounts.find_by!(name: "Home")

    assert_difference -> { @plan.accounts.not_deleted.count }, -1 do
      delete "#{@base}/accounts/#{home.public_id}"
    end
    assert_redirected_to @base
    follow_redirect!
    assert_response :success
    assert_equal(-9_750_000, @car.reload.balance)
    assert_equal "Car", @plan.accounts.not_deleted.find_by!(type: "autoLoan").name
  end

  test "escrow is a mortgage-only field: other loan types ignore it" do
    # [reference, audit 2026-11-30] YNAB asks the escrow question in mortgage
    # setup only; the server mirrors that gate for crafted posts.
    post "#{@base}/accounts", params: { account: mortgage_params(type: "autoLoan", escrow_choice: "bogus", escrow: "not a number") }
    car2 = @plan.accounts.find_by!(name: "Home")
    assert_equal "autoLoan", car2.type
    assert_nil car2.escrow
  end
end
