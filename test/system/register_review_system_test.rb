require "application_system_test_case"

# #415 in a real browser: Match and Unmatch, then Approve and Reject, on rows an
# import left needing approval. Synthetic data only. Set REVIEW_PROOF=<directory>
# to save screenshots.
class RegisterReviewSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Review demo")
    @checking = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    @category = @plan.category_groups.create!(name: "Essentials").categories.create!(budget: @plan, name: "Pantry")
    @writer = TransactionWriter.new(@plan)
    @today = Date.current.iso8601
  end

  def add(payee, amount, memo: "", cleared: "uncleared", approved: true, import_id: nil, category: @category)
    @writer.persist_new!(@writer.build({ "account_id" => @checking.public_id, "date" => @today, "amount" => amount, "category_id" => category&.public_id,
      "payee_name" => payee, "memo" => memo, "cleared" => cleared, "approved" => approved, "import_id" => import_id }.compact))
  end

  def sign_in
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit users_budget_account_transactions_path(@plan.public_id, @checking.public_id)
  end

  def tick(payee) = find("input[aria-label='Select transaction #{@today} #{payee}']").click
  def shot(name) = (save_screenshot(File.join(ENV["REVIEW_PROOF"], "budgetify-review-#{name}.png")) if ENV["REVIEW_PROOF"].present?)

  test "[reference] Match two ticked rows into one, Unmatch gives two again, with a Matched chip and no popups" do
    add("Typed Cafe", -3_210, memo: "typed memo")
    add("Bank Cafe", -3_210, memo: "bank memo", cleared: "cleared", approved: false, import_id: "CSV:-3210:#{@today}:1")
    sign_in
    assert_selector "td[data-label=Payee]", count: 3
    tick("Typed Cafe")
    assert_no_button "Match"
    tick("Bank Cafe")
    shot("before-match")
    click_button "Match"
    assert_text "Transactions matched."
    assert_selector "td[data-label=Payee]", count: 2
    assert_selector ".register-chip--matched", text: "Matched"
    assert_selector "td[data-label=Memo]", text: "typed memo"
    assert_selector "td[data-label=Status]", text: "Cleared"
    shot("matched")
    tick("Typed Cafe")
    assert_no_button "Approve"
    click_button "Unmatch"
    assert_text "Transaction unmatched."
    assert_selector "td[data-label=Payee]", count: 3
    assert_no_selector ".register-chip--matched"
    assert_selector "td[data-label=Memo]", text: "typed memo"
    assert_no_selector "td[data-label=Memo]", text: "bank memo" # [reference] match_again.json: the imported memo is dropped by Match
    shot("unmatched")
    assert_equal 100_000 - 6_420, @checking.reload.balance
  end

  test "[reference] Approve one row, then Reject another, with no confirmation" do
    add("Bank One", -1_000, cleared: "cleared", approved: false, import_id: "CSV:-1000:#{@today}:1")
    add("Bank Two", -2_000, cleared: "cleared", approved: false, import_id: "CSV:-2000:#{@today}:1")
    sign_in
    assert_selector ".register-chip--attention", text: "Unapproved", count: 2
    tick("Bank One")
    shot("before-approve")
    click_button "Approve"
    assert_text "1 transaction approved."
    assert_selector ".register-chip--attention", text: "Unapproved", count: 1
    tick("Bank Two")
    click_button "Reject"
    assert_text "1 transaction rejected."
    assert_no_selector "td[data-label=Payee]", text: "Bank Two"
    assert_selector "td[data-label=Payee]", text: "Bank One"
    shot("after-reject")
    assert_equal 100_000 - 1_000, @checking.reload.balance
    click_button "Undo"
    assert_text "Undid rejecting the transactions."
    assert_selector "td[data-label=Payee]", text: "Bank Two"
  end
end
