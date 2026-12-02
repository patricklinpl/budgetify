require "test_helper"

# #66 LOAN-08 [reference, captured 2026-12-02]: YNAB's loan page carries a
# simulator banner, "Make a plan to crush your debts with the loan payoff
# simulator" with a [Try It Now] button and an X. [reference-inferred,
# unconfirmed whether per user or per plan] dismissing it is remembered and
# behaves globally: loans created after the dismissal show no banner, and a
# pre-existing never-dismissed loan shows none either. Stored per budget.
class LoanSimulatorBannerTest < ActionDispatch::IntegrationTest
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
    @page = "#{@acct}/transactions"
  end

  teardown { Rails.cache.clear }

  test "an open loan shows the simulator banner with Try It Now and a dismiss control [reference]" do
    get @page
    assert_select ".loan-banner[aria-label='Loan payoff simulator']" do
      assert_select "a", text: "Try It Now"
      assert_select ".loan-banner__dismiss"
    end
  end

  test "Try It Now opens the account's edit page at the simulator [reference]" do
    get @page
    assert_select ".loan-banner[aria-label='Loan payoff simulator'] a[href='#{@acct}/edit#loan-simulator']"
  end

  test "dismissing the banner is remembered and hides it for every loan in the plan [reference-inferred]" do
    post "#{@acct}/dismiss_banner", params: { banner: "simulator" }
    assert_redirected_to @page
    get @page
    assert_select ".loan-banner[aria-label='Loan payoff simulator']", false
    # A pre-existing never-dismissed loan shows no banner.
    post "#{@base}/accounts", params: { account: { name: "Truck", type: "autoLoan", balance: "5000", rate: "5", payment: "150", pair: "existing", pair_category: @cat.public_id } }
    truck = @plan.accounts.find_by!(name: "Truck")
    get "#{@base}/accounts/#{truck.public_id}/transactions"
    assert_select ".loan-banner[aria-label='Loan payoff simulator']", false
  end

  test "a closed loan shows no simulator banner [engineering, not observed in the reference]" do
    post "#{@acct}/close"
    get @page
    assert_select ".loan-banner[aria-label='Loan payoff simulator']", false
  end
end
