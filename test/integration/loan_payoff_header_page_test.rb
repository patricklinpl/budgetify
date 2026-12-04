require "test_helper"

class LoanPayoffHeaderPageTest < ActionDispatch::IntegrationTest
  test "the loan register shows stat strip with Payoff Date and a cash register does not [reference]" do
    user = users(:one)
    post session_path, params: { email_address: user.email_address, password: "password" }
    plan = user.budgets.create!(name: "Household")
    loan = Account.open!(budget: plan, attributes: { "name" => "Car", "type" => "autoLoan", "balance" => -9_750_000 })
    loan.update!(interest_rate: 6, minimum_payment: 400_000)
    cash = Account.open!(budget: plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 1_000_000 })
    get "/users/budgets/#{plan.public_id}/accounts/#{loan.public_id}/transactions"
    assert_select ".loan-stats[aria-label='Loan details']"
    assert_equal [ "Remaining Balance", "Interest Rate", "Minimum Payment", "Payoff Date" ], css_select(".loan-stat__label").map(&:text)
    assert_select ".loan-stat__value", { count: 1, text: "$9,750.00" }
    assert_select ".loan-stat__value", { count: 1, text: "6%" }
    assert_select ".loan-stat__value", { count: 1, text: "$400.00" }
    assert_select ".loan-stat__value", { count: 1, text: /\A[A-Z][a-z]{2} \d{4}\z/ }
    get "/users/budgets/#{plan.public_id}/accounts/#{cash.public_id}/transactions"
    assert_select ".loan-stats", false
  end

  test "the strip adds Escrow only when set, and a closed loan shows -- for the payoff date [reference]" do
    user = users(:one)
    post session_path, params: { email_address: user.email_address, password: "password" }
    plan = user.budgets.create!(name: "Household")
    loan = Account.open!(budget: plan, attributes: { "name" => "Home", "type" => "mortgage", "balance" => -9_750_000 })
    loan.update!(interest_rate: 6, minimum_payment: 300_000, escrow: 50_000)
    path = "/users/budgets/#{plan.public_id}/accounts/#{loan.public_id}/transactions"
    get path
    assert_equal [ "Remaining Balance", "Interest Rate", "Minimum Payment", "Escrow", "Payoff Date" ], css_select(".loan-stat__label").map(&:text)
    assert_equal "$50.00", css_select(".loan-stat__value")[3].text
    loan.update!(closed: true)
    get path
    assert_equal "--", css_select(".loan-stat__value").last.text
  end
end
