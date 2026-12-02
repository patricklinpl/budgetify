require "test_helper"

class LoanHeaderActionsTest < ActionDispatch::IntegrationTest
  setup do
    user = users(:one)
    post session_path, params: { email_address: user.email_address, password: "password" }
    @plan = user.budgets.create!(name: "Household")
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Car", "type" => "autoLoan", "balance" => -9_750_000 })
    @loan.update!(interest_rate: 6, minimum_payment: 300_000)
  end

  def page(account) = get("/users/budgets/#{@plan.public_id}/accounts/#{account.public_id}/transactions")

  test "a new loan shows its subtype, 'Updated never' and the two action buttons [reference]" do
    page(@loan)
    assert_select ".loan-header__subtype", "Auto Loan"
    assert_select ".loan-header__updated", /Updated never/
    assert_select ".loan-header__actions a", text: "Update Balance"
    assert_select ".loan-header__actions a", text: "Add Activity"
  end

  test "Updated counts days since the last balance adjustment [engineering]" do
    travel_to Date.new(2026, 12, 2) do
      @loan.adjust_balance!(-9_000_000)
      page(@loan)
      assert_select ".loan-header__updated", /Updated today/
    end
    travel_to Date.new(2026, 12, 11) do
      page(@loan)
      assert_select ".loan-header__updated", /Updated 9 days ago/
    end
    travel_to Date.new(2026, 12, 3) do
      page(@loan)
      assert_select ".loan-header__updated", /Updated 1 day ago/
    end
  end

  test "a closed loan greys Add Activity and keeps Update Balance (uncaptured gap) [engineering]" do
    @loan.close!
    page(@loan)
    assert_select ".loan-header__disabled[aria-disabled='true']", text: "Add Activity"
    assert_select ".loan-header__actions a", text: "Add Activity", count: 0
    assert_select ".loan-header__actions a", text: "Update Balance"
  end

  test "each loan subtype shows its own label and a cash account shows no header" do
    { "mortgage" => "Mortgage", "studentLoan" => "Student Loan", "medicalDebt" => "Medical Debt" }.each do |type, label|
      loan = Account.open!(budget: @plan, attributes: { "name" => label, "type" => type, "balance" => -1_000_000 })
      page(loan)
      assert_select ".loan-header__subtype", label
    end
    cash = Account.open!(budget: @plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 1_000_000 })
    page(cash)
    assert_select ".loan-header", false
  end
end
