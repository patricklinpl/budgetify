require "test_helper"

class LoanPairedPanelTest < ActionDispatch::IntegrationTest
  setup do
    user = users(:one)
    post session_path, params: { email_address: user.email_address, password: "password" }
    @plan = user.budgets.create!(name: "Household")
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Car", "type" => "autoLoan", "balance" => -9_750_000 })
    @loan.update!(interest_rate: 6, minimum_payment: 300_000)
    group = @plan.category_groups.create!(name: "Audit")
    @category = group.categories.create!(budget: @plan, name: "Loan Payment")
  end

  def page = get("/users/budgets/#{@plan.public_id}/accounts/#{@loan.public_id}/transactions")

  test "an unpaired loan has no panel" do
    page
    assert_select ".loan-paired", false
  end

  test "a paired loan with a $400 Debt Payment Target shows the five fields, Available $0.00 unmet [reference]" do
    @loan.update!(paired_category: @category)
    @category.update!(goal_type: "DEBT", goal_cadence: 1, goal_target: 400_000)
    page
    assert_select "details.loan-paired[open] summary", "Paired Plan Category"
    assert_select ".loan-paired__body a", "Audit: Loan Payment"
    assert_select ".loan-paired__pill", "$0.00"
    assert_select ".loan-paired__pill--met", false
    labels = css_select(".loan-paired__body dt").map(&:text)
    assert_equal [ "Category", "Available to spend", "Target", "Frequency", "Due" ], labels
    assert_select ".loan-paired__body dd", "$400.00"
    assert_select ".loan-paired__body dd", "Monthly Debt Payment"
    assert_select ".loan-paired__body dd", "by the End of the Month"
  end

  test "a due day of 15 reads 'by the 15th' [reference]" do
    @loan.update!(paired_category: @category)
    @category.update!(goal_type: "DEBT", goal_cadence: 1, goal_target: 400_000, goal_day: 15)
    page
    assert_select ".loan-paired__body dd", "by the 15th"
  end

  test "a paired category with no target shows only Category and Available [engineering]" do
    @loan.update!(paired_category: @category)
    page
    assert_equal [ "Category", "Available to spend" ], css_select(".loan-paired__body dt").map(&:text)
  end
end
