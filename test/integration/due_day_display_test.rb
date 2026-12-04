require "test_helper"

# #66 LOAN-08 due-day display slice: the target page and the loan account
# page carry the due day. The grid-row change waits on the funded-state
# capture (next-capture list) and is out of scope here. [reference,
# captured 2026-12-01] unless tagged otherwise.
class DueDayDisplayTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = @user.budgets.create!(name: "Household")
    @base = "/users/budgets/#{@plan.public_id}"
    group = @plan.category_groups.create!(name: "Wants")
    @cat = group.categories.create!(budget: @plan, name: "Loan Cat")
    @loan = @plan.accounts.create!(name: "Car", type: "autoLoan", interest_rate: 6, minimum_payment: 300_000, paired_category: @cat)
    MonthlyTarget.set_debt!(@cat, 400_000, month: Date.current.beginning_of_month)
    @cat.reload
  end

  teardown { Rails.cache.clear }

  test "Last Day shows End of the Month on the target page and the account page [reference]" do
    get "#{@base}/categories/#{@cat.public_id}/target"
    assert_response :ok
    assert_select "p", /By the End of the Month\./

    get "#{@base}/accounts/#{@loan.public_id}/edit"
    assert_response :ok
    assert_select "p", "Due: by the End of the Month."
  end

  test "a set due day shows the ordinal on the target page and the account page [reference]" do
    @cat.update!(goal_day: 15)
    get "#{@base}/categories/#{@cat.public_id}/target"
    assert_response :ok
    assert_select "p", /By the 15th of the Month\./

    get "#{@base}/accounts/#{@loan.public_id}/edit"
    assert_response :ok
    assert_select "p", "Due: by the 15th."
  end

  test "a paired loan without a debt target shows no Due line" do
    MonthlyTarget.clear!(@cat)
    get "#{@base}/accounts/#{@loan.public_id}/edit"
    assert_response :ok
    assert_select "p", { text: /^Due: /, count: 0 }
  end

  test "a plain monthly target carries no due-day phrase" do
    group = @plan.category_groups.create!(name: "Bills")
    plain = group.categories.create!(budget: @plan, name: "Groceries")
    MonthlyTarget.set!(plain, 300_000, month: Date.current.beginning_of_month)
    get "#{@base}/categories/#{plain.public_id}/target"
    assert_response :ok
    assert_select "p", { text: /of the Month/, count: 0 }
  end
end
