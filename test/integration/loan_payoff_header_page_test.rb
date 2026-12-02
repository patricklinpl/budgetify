require "test_helper"

class LoanPayoffHeaderPageTest < ActionDispatch::IntegrationTest
  test "the loan register shows Payoff Date and a cash register does not [reference]" do
    user = users(:one)
    post session_path, params: { email_address: user.email_address, password: "password" }
    plan = user.budgets.create!(name: "Household")
    loan = Account.open!(budget: plan, attributes: { "name" => "Car", "type" => "autoLoan", "balance" => -9_750_000 })
    loan.update!(interest_rate: 6, minimum_payment: 400_000)
    cash = Account.open!(budget: plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 1_000_000 })
    get "/users/budgets/#{plan.public_id}/accounts/#{loan.public_id}/transactions"
    assert_select "p[aria-label='Payoff date']", /Payoff Date\s+[A-Z][a-z]{2} \d{4}/
    get "/users/budgets/#{plan.public_id}/accounts/#{cash.public_id}/transactions"
    assert_select "p[aria-label='Payoff date']", false
  end
end
