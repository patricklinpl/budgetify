require "test_helper"

class LoanBannerDismissTest < ActionDispatch::IntegrationTest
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

  test "closing shows both banners, each with a dismiss control [reference]" do
    post "#{@acct}/close"
    get @page
    assert_select ".loan-banner--celebrate .loan-banner__dismiss"
    assert_select ".loan-banner[aria-label='Pair your loan'] .loan-banner__dismiss"
  end

  test "dismissing the celebration persists across reload and re-open; the pairing banner stays [reference]" do
    post "#{@acct}/close"
    post "#{@acct}/dismiss_banner", params: { banner: "celebration" }
    assert_redirected_to @page
    get @page
    assert_select ".loan-banner--celebrate", false
    assert_select ".loan-banner[aria-label='Pair your loan']"
    post "#{@acct}/reopen"
    get @page
    assert_select ".loan-banner--celebrate", false
  end

  test "an undismissed celebration is still shown after a re-open [reference, spec section 12]" do
    post "#{@acct}/close"
    post "#{@acct}/reopen"
    get @page
    assert_select ".loan-banner--celebrate"
  end

  test "dismissing the pairing banner persists [reference]" do
    post "#{@acct}/close"
    post "#{@acct}/dismiss_banner", params: { banner: "pair" }
    get @page
    assert_select ".loan-banner[aria-label='Pair your loan']", false
    assert_select ".loan-banner--celebrate"
  end

  test "the celebration does not come back on a second close once dismissed [engineering, one observation in the reference]" do
    post "#{@acct}/close"
    post "#{@acct}/dismiss_banner", params: { banner: "celebration" }
    post "#{@acct}/reopen"
    post "#{@acct}/close"
    get @page
    assert_select ".loan-banner--celebrate", false
  end

  test "an unknown banner name changes nothing" do
    post "#{@acct}/close"
    post "#{@acct}/dismiss_banner", params: { banner: "nope" }
    assert_nil @loan.reload.celebration_dismissed_at
    assert_nil @loan.pair_banner_dismissed_at
  end

  test "dismissing is scoped to the signed-in user's plan" do
    other = users(:two).budgets.create!(name: "Other")
    acct = other.accounts.create!(name: "Theirs", type: "autoLoan")
    post "/users/budgets/#{other.public_id}/accounts/#{acct.public_id}/dismiss_banner", params: { banner: "pair" }
    assert_response :not_found
    assert_nil acct.reload.pair_banner_dismissed_at
  end
end
