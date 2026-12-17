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
      assert_select "p", text: /\$20\.00 Escrow/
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
    assert_select "p", text: /\$20\.00 Escrow/
  end

  # #66 LOAN-08 escrow on subtype switch [reference, captured 2026-12-01]:
  # saving Auto Loan -> Mortgage with escrow $50.00 gains the "$50.00
  # Escrow" metric, one "-$50.00 Escrow Held / Set aside by your lender"
  # activity line, and the balance folds the escrow in (9,750 -> 9,800);
  # the paired category target is unchanged.
  test "switching to Mortgage with an escrow amount adds the Escrow Held line and folds the balance [reference]" do
    group = @plan.category_groups.create!(name: "Wants")
    cat = group.categories.create!(budget: @plan, name: "Car Payment")
    @car.update!(paired_category: cat)
    patch "#{@base}/categories/#{cat.public_id}/target", params: { target: { amount: "400" } }
    assert_equal 400_000, cat.reload.goal_target

    patch "#{@base}/accounts/#{@car.public_id}", params: { account: {
      name: "Car", type: "mortgage", rate: "6", payment: "300", escrow: "50.00", pair_category: cat.public_id } }
    assert_redirected_to "#{@base}?account=#{@car.public_id}"
    @car.reload
    assert_equal [ "mortgage", 50_000 ], [ @car.type, @car.escrow ]
    assert_equal -9_800_000, @car.balance
    row = @car.transactions.not_deleted.find_by(loan_kind: "escrow_hold")
    assert row, "expected the Escrow Held line"
    assert_equal [ -50_000, "Escrow Held", "Set aside by your lender" ],
      [ row.amount, row.payee&.name, row.memo ]
    assert_equal 400_000, cat.reload.goal_target
  end

  # [reference, captured 2026-12-01] the field blurs empty to "0.00" and
  # saving 0.00 removes the escrow line and restores the balance with no
  # adjustment transaction.
  test "saving escrow 0.00 removes the Escrow Held line and restores the balance [reference]" do
    @car.update!(type: "mortgage", escrow: 50_000)
    @car.sync_escrow_hold!(50_000)
    assert_equal -9_800_000, @car.reload.balance

    assert_no_difference -> { Transaction.count } do
      patch "#{@base}/accounts/#{@car.public_id}", params: { account: {
        name: "Car", type: "mortgage", rate: "6", payment: "300", escrow: "0.00", pair_category: "" } }
    end
    @car.reload
    assert_equal 0, @car.escrow.to_i
    assert_equal -9_750_000, @car.balance
    assert_nil @car.transactions.not_deleted.find_by(loan_kind: "escrow_hold")
  end

  # [engineering] the reference traps the escrow into Today's Balance when
  # leaving Mortgage; this Edit Account has no balance field, so the switch
  # strips the escrow and its line instead (YNAB's documented clean path:
  # zero the escrow first).
  test "switching away from Mortgage strips the escrow and its line [engineering]" do
    @car.update!(type: "mortgage", escrow: 50_000)
    @car.sync_escrow_hold!(50_000)
    assert_equal -9_800_000, @car.reload.balance

    patch "#{@base}/accounts/#{@car.public_id}", params: { account: {
      name: "Car", type: "autoLoan", rate: "6", payment: "300", pair_category: "" } }
    @car.reload
    assert_equal [ "autoLoan", nil ], [ @car.type, @car.escrow ]
    assert_equal -9_750_000, @car.balance
    assert_nil @car.transactions.not_deleted.find_by(loan_kind: "escrow_hold")
  end

  # [engineering] an escrow amount change keeps a single hold line at the
  # current amount (unobserved in the reference).
  test "changing the escrow amount retargets the single hold line [engineering]" do
    @car.update!(type: "mortgage", escrow: 50_000)
    @car.sync_escrow_hold!(50_000)

    patch "#{@base}/accounts/#{@car.public_id}", params: { account: {
      name: "Car", type: "mortgage", rate: "6", payment: "300", escrow: "70", pair_category: "" } }
    @car.reload
    assert_equal 70_000, @car.escrow
    assert_equal -9_820_000, @car.balance
    rows = @car.transactions.not_deleted.where(loan_kind: "escrow_hold")
    assert_equal 1, rows.count
    assert_equal -70_000, rows.sole.amount
  end

  test "an escrow hold write failure rolls back both the loan settings and hold ledger" do
    @car.update!(type: "mortgage", escrow: 20_000)
    @car.sync_escrow_hold!(20_000)
    hold = @car.transactions.not_deleted.find_by!(loan_kind: Account::ESCROW_HOLD_KIND)
    snapshot = -> { [ @car.reload.attributes, hold.reload.attributes, @plan.reload.attributes, ready_to_assign ] }
    before = snapshot.call
    injected_error = Class.new(StandardError)
    account_id = @car.id
    attempted = nil
    fail_after_hold_update = -> {
      if id == hold.id
        account = Account.find(account_id)
        attempted = [ account.name, account.escrow, account.balance, Transaction.find(id).amount ]
        raise injected_error, "synthetic escrow hold failure"
      end
    }

    Transaction.set_callback(:update, :after, fail_after_hold_update)
    begin
      assert_raises(injected_error) do
        patch "#{@base}/accounts/#{@car.public_id}", params: { account: {
          name: "Renamed mortgage", type: "mortgage", rate: "7", payment: "350", escrow: "30", pair_category: "" } }
      end
    ensure
      Transaction.skip_callback(:update, :after, fail_after_hold_update)
    end

    # The fault happened after settings, reversal of the old hold, and the
    # retargeted hold write, not before the controller did any work.
    assert_equal [ "Renamed mortgage", 30_000, -9_750_000, -30_000 ], attempted
    assert_equal [ "Car", 20_000, -9_770_000, -20_000 ], [ @car.reload.name, @car.escrow, @car.balance, hold.reload.amount ]
    assert_equal before, snapshot.call, "the failed request must not commit settings or ledger changes"
  end

  test "switching to Mortgage with an invalid escrow amount is refused and nothing is written" do
    assert_no_difference -> { Transaction.count } do
      patch "#{@base}/accounts/#{@car.public_id}", params: { account: {
        name: "Car", type: "mortgage", rate: "6", payment: "300", escrow: "abc", pair_category: "" } }
    end
    assert_response :unprocessable_entity
    assert_equal [ "autoLoan", nil ], [ @car.reload.type, @car.escrow ]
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
