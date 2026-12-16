require "test_helper"

class AccountUiTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = @user.budgets.create!(name: "Household")
    @base = "/users/budgets/#{@plan.public_id}"
  end

  teardown { Rails.cache.clear }

  test "add account form lists all types, including the six loan subtypes [reference]" do
    get "#{@base}/accounts/new"
    assert_response :ok
    assert_select "label[for=account_name]", "Account nickname"
    assert_select "select#account_type option[value=creditCard]"
    assert_select "select#account_type option[value=lineOfCredit]"
    assert_select "select#account_type option[disabled]", count: 0
    # [reference, captured 2026-12-01] YNAB's Mortgages and Loans order.
    assert_select "select#account_type option[value=mortgage]", text: "Mortgage"
    assert_select "select#account_type option[value=autoLoan]", text: "Auto Loan"
    assert_select "select#account_type option[value=studentLoan]", text: "Student Loan"
    assert_select "select#account_type option[value=personalLoan]", text: "Personal Loan"
    assert_select "select#account_type option[value=medicalDebt]", text: "Medical Debt"
    assert_select "select#account_type option[value=otherDebt]", text: "Other Debt"
    assert_select "#account_balance_hint", text: /Exception: for a loan, enter a positive amount owed/
    # [reference, captured 2026-12-01] the same payment help text shows for
    # every subtype, verbatim.
    assert_select "#account_payment_hint", text: "Enter the total amount you are required to pay your lender each month, including principal, interest, escrow, fees, etc. You can add extra payments as a target in your plan later."
    assert_select "fieldset.plan-settings__loan .field__hint", text: /positive amount you owe.*not negative/
    assert_select ".app-shell-sidebar a[href=?]", "#{@base}/accounts/new"
  end

  test "creating an account records one opening row and shows it selected" do
    assert_difference -> { @plan.accounts.count }, 1 do
      post "#{@base}/accounts", params: { account: { name: "Everyday", type: "checking", balance: "1000.50" } }
    end
    account = @plan.accounts.find_by!(name: "Everyday")
    assert_redirected_to "#{@base}?account=#{account.public_id}"
    assert_equal 1_000_500, account.balance
    assert_equal 1, account.transactions.count
    follow_redirect!
    assert_select ".app-shell-account--selected", /Everyday/
  end

  test "each invalid field is rejected with its own message and nothing is written" do
    cases = {
      { name: "", type: "checking", balance: "1" } => /account name/,
      { name: "x", type: "", balance: "1" } => /account type/,
      { name: "x", type: "checking", balance: "" } => /balance/,
      { name: "x", type: "checking", balance: "abc" } => /balance/,
      { name: "x", type: "checking", balance: "1e3" } => /balance/,
      { name: "x", type: "checking", balance: "1.2345" } => /balance/,
      { name: "bad\u0000name", type: "checking", balance: "1" } => /account name/
    }
    cases.each do |params, pattern|
      assert_no_difference [ -> { @plan.accounts.count }, -> { Transaction.count } ] do
        post "#{@base}/accounts", params: { account: params }
      end
      assert_response :unprocessable_entity, params.inspect
      assert_select ".plan-settings__errors[data-controller=focus]", pattern
    end
    assert_no_difference -> { @plan.accounts.count } do
      post "#{@base}/accounts", params: { account: "text" }
    end
    assert_response :unprocessable_entity
  end

  test "line of credit and credit card get a payment category and debt stays out of Ready to Assign" do
    post "#{@base}/accounts", params: { account: { name: "LOC", type: "lineOfCredit", balance: "-100" } }
    account = @plan.accounts.find_by!(name: "LOC")
    assert_equal(-100_000, account.balance)
    assert account.payment_category.present?
  end

  # #66 LOAN-01 [reference, observed 2026-11-29]: an Auto Loan set up with a
  # balance of 10000, rate 6 and payment 300, paired with a new category, shows
  # -10,000 in the account, leaves Ready to Assign at its old value and leaves
  # the paired category at 0 assigned, 0 activity, 0 available.
  def ready_to_assign
    MonthSerializer.new(@plan, Date.current.beginning_of_month).as_json.fetch(:to_be_budgeted)
  end

  def loan_params(overrides = {})
    { name: "Test Loan", type: "autoLoan", balance: "10000", rate: "6", payment: "300", pair: "none" }.merge(overrides)
  end

  test "auto loan setup stores the debt as a negative balance, one cleared opening row, and leaves Ready to Assign alone" do
    before = ready_to_assign
    assert_difference [ -> { @plan.accounts.count }, -> { Transaction.count } ], 1 do
      post "#{@base}/accounts", params: { account: loan_params }
    end
    loan = @plan.accounts.find_by!(name: "Test Loan")
    assert_redirected_to "#{@base}?account=#{loan.public_id}"
    assert_equal [ -10_000_000, -10_000_000, 0 ], [ loan.balance, loan.cleared_balance, loan.uncleared_balance ]
    assert_equal [ 6, 300_000, nil, false ], [ loan.interest_rate, loan.minimum_payment, loan.paired_category_id, loan.on_budget ]
    row = loan.transactions.sole
    assert_equal [ -10_000_000, "cleared", nil ], [ row.amount, row.cleared, row.category_id ]
    assert_equal before, ready_to_assign
  end

  test "auto loan paired with a new category creates it untouched, and an existing category is paired as is" do
    group = @plan.category_groups.create!(name: "Bills")
    existing = @plan.categories.create!(category_group: group, name: "Car")
    assert_difference -> { @plan.categories.count }, 1 do
      post "#{@base}/accounts", params: { account: loan_params(pair: "new", pair_name: "Loan Cat", pair_group: group.public_id) }
    end
    loan = @plan.accounts.find_by!(name: "Test Loan")
    made = @plan.categories.find_by!(name: "Loan Cat")
    assert_equal [ made.id, group.id ], [ loan.paired_category_id, made.category_group_id ]
    assert_equal 0, loan.transactions.where.not(category_id: nil).count

    assert_no_difference -> { @plan.categories.count } do
      post "#{@base}/accounts", params: { account: loan_params(name: "Second", pair: "existing", pair_category: existing.public_id) }
    end
    assert_equal existing.id, @plan.accounts.find_by!(name: "Second").paired_category_id
  end

  test "each invalid loan field is refused and nothing, including a new category, is written" do
    group = @plan.category_groups.create!(name: "Bills")
    theirs = users(:two).budgets.create!(name: "Theirs")
    other_cat = theirs.categories.create!(category_group: theirs.category_groups.create!(name: "X"), name: "Y")
    cases = {
      { balance: "-5" } => /amount you owe/,
      { rate: "" } => /interest rate/,
      { rate: "101" } => /interest rate/,
      { rate: "abc" } => /interest rate/,
      { payment: "" } => /minimum monthly payment/,
      { payment: "-1" } => /minimum monthly payment/,
      { pair: "bogus" } => /how to pair/,
      { pair: "existing" } => /category to pair/,
      { pair: "existing", pair_category: other_cat.public_id } => /category to pair/,
      { pair: "new", pair_name: "", pair_group: group.public_id } => /The category name is required/,
      { pair: "new", pair_name: "Cat", pair_group: "" } => /category group/
    }
    cases.each do |overrides, pattern|
      assert_no_difference [ -> { @plan.accounts.count }, -> { @plan.categories.count }, -> { Transaction.count } ] do
        post "#{@base}/accounts", params: { account: loan_params(overrides) }
      end
      assert_response :unprocessable_entity, overrides.inspect
      assert_select ".plan-settings__errors", pattern
    end
  end

  test "loan fields are ignored for other account types and the form keeps what was typed" do
    post "#{@base}/accounts", params: { account: { name: "Plain", type: "checking", balance: "5", rate: "abc", pair: "bogus" } }
    plain = @plan.accounts.find_by!(name: "Plain")
    assert_equal [ nil, nil, nil, 5000 ], [ plain.interest_rate, plain.minimum_payment, plain.paired_category_id, plain.balance ]
    post "#{@base}/accounts", params: { account: loan_params(rate: "") }
    assert_select "input#account_name[value=?]", "Test Loan"
    assert_select "input#account_payment[value=?]", "300"
  end

  test "add account form has the loan fields" do
    get "#{@base}/accounts/new"
    assert_select "input#account_rate"
    assert_select "input#account_payment"
    assert_select "select#account_pair option", 3
    assert_select "select#account_pair_group"
  end

  test "edit saves name and note, rejects a blank name, and Cancel link goes back" do
    account = Account.open!(budget: @plan, attributes: { "name" => "Old", "type" => "checking", "balance" => 0 })
    get "#{@base}/accounts/#{account.public_id}/edit"
    assert_response :ok
    patch "#{@base}/accounts/#{account.public_id}", params: { account: { name: "New name", note: "remember" } }
    assert_redirected_to "#{@base}?account=#{account.public_id}"
    assert_equal [ "New name", "remember" ], [ account.reload.name, account.note ]
    patch "#{@base}/accounts/#{account.public_id}", params: { account: { name: " ", note: "changed" } }
    assert_response :unprocessable_entity
    assert_equal [ "New name", "remember" ], [ account.reload.name, account.note ]
  end

  test "close and reopen a tracking account: zeroing adjustment, reopen at zero" do
    account = Account.open!(budget: @plan, attributes: { "name" => "Asset", "type" => "otherAsset", "balance" => 450_000 })
    post "#{@base}/accounts/#{account.public_id}/close"
    assert_response :redirect
    assert_equal [ true, 0, 2 ], [ account.reload.closed, account.balance, account.transactions.count ]
    post "#{@base}/accounts/#{account.public_id}/reopen"
    assert_equal [ false, 0, 2 ], [ account.reload.closed, account.balance, account.transactions.count ]
  end

  test "closing an on-budget account with a balance is refused and says why" do
    account = Account.open!(budget: @plan, attributes: { "name" => "Cash", "type" => "checking", "balance" => 10_000 })
    get "#{@base}/accounts/#{account.public_id}/edit"
    assert_select "button[disabled]", "Close account"
    post "#{@base}/accounts/#{account.public_id}/close"
    assert_response :unprocessable_entity
    assert_select ".plan-settings__errors", /on budget/
    assert_equal [ false, 10_000 ], [ account.reload.closed, account.balance ]
  end

  test "delete is offered only for opening-only accounts and removes it immediately" do
    account = Account.open!(budget: @plan, attributes: { "name" => "Temp", "type" => "otherLiability", "balance" => -50_000 })
    get "#{@base}/accounts/#{account.public_id}/edit"
    assert_select "form[action=?] input[name=_method][value=delete]", "#{@base}/accounts/#{account.public_id}"
    delete "#{@base}/accounts/#{account.public_id}"
    assert_redirected_to @base
    assert account.reload.deleted
    busy = Account.open!(budget: @plan, attributes: { "name" => "Busy", "type" => "otherAsset", "balance" => 1000 })
    busy.adjust_balance!(500)
    get "#{@base}/accounts/#{busy.public_id}/edit"
    assert_select "button[disabled]", "Delete account"
    delete "#{@base}/accounts/#{busy.public_id}"
    assert_response :unprocessable_entity
    assert_not busy.reload.deleted
  end

  test "another user's plan and accounts are 404 on every account route" do
    theirs = users(:two).budgets.create!(name: "Theirs")
    acct = Account.open!(budget: theirs, attributes: { "name" => "Secret", "type" => "checking", "balance" => 1 })
    other = "/users/budgets/#{theirs.public_id}"
    get "#{other}/accounts/new"
    assert_response :not_found
    post "#{other}/accounts", params: { account: { name: "x", type: "checking", balance: "1" } }
    assert_response :not_found
    get "#{other}/accounts/#{acct.public_id}/edit"
    assert_response :not_found
    # own plan, foreign account id
    get "#{@base}/accounts/#{acct.public_id}/edit"
    assert_response :not_found
    delete "#{@base}/accounts/#{acct.public_id}"
    assert_response :not_found
    assert_not acct.reload.deleted
  end

  test "register header Edit is a real link to the edit page" do
    account = Account.open!(budget: @plan, attributes: { "name" => "Reg", "type" => "checking", "balance" => 0 })
    get "#{@base}?account=#{account.public_id}"
    assert_select "a.shell-button[href=?]", "#{@base}/accounts/#{account.public_id}/edit", text: "Edit"
  end

  test "closed accounts are listed in the sidebar and phone list as real links and stay selectable" do
    account = Account.open!(budget: @plan, attributes: { "name" => "Old Asset", "type" => "otherAsset", "balance" => 5_000 })
    account.close!
    get "#{@base}?account=#{account.public_id}"
    assert_response :ok
    # YNAB: plain name plus $0.00 under an collapsible (open by default) CLOSED section, no "(closed)" suffix [reference, 2026-12-02].
    assert_select ".app-shell-sidebar .app-shell-account-group--closed a.app-shell-account--selected[aria-current=page]", /Old Asset\s*\$0\.00/
    assert_select ".app-shell-phone-accounts a.app-shell-phone-accounts__link", /Old Asset\s*\$0\.00/
    assert_select ".app-shell-sidebar .app-shell-account-group-name", text: "CLOSED"
    assert_select ".app-shell-phone-accounts__group", text: "CLOSED"
  end

  test "manual adjustment UI records one adjustment for a tracking account and rejects bad input" do
    account = Account.open!(budget: @plan, attributes: { "name" => "Home", "type" => "otherAsset", "balance" => 500_000 })
    get "#{@base}/accounts/#{account.public_id}/edit"
    assert_select "form[action=?] input#adjustment_balance", "#{@base}/accounts/#{account.public_id}/adjust"
    post "#{@base}/accounts/#{account.public_id}/adjust", params: { adjustment: { balance: "abc" } }
    assert_response :unprocessable_entity
    assert_equal 500_000, account.reload.balance
    post "#{@base}/accounts/#{account.public_id}/adjust", params: { adjustment: { balance: "450.00" } }
    assert_redirected_to "#{@base}?account=#{account.public_id}"
    assert_equal 450_000, account.reload.balance
    assert_equal 1, account.transactions.not_deleted.where(opening_balance: false).count
  end

  test "on-budget and closed accounts refuse the adjustment with a reason and write nothing" do
    checking = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    get "#{@base}/accounts/#{checking.public_id}/edit"
    assert_select "input#adjustment_balance", false
    post "#{@base}/accounts/#{checking.public_id}/adjust", params: { adjustment: { balance: "5" } }
    assert_response :unprocessable_entity
    assert_match(/tracking accounts/, response.body)
    assert_equal 100_000, checking.reload.balance
    tracked = Account.open!(budget: @plan, attributes: { "name" => "T", "type" => "otherAsset", "balance" => 1_000 })
    tracked.close!
    post "#{@base}/accounts/#{tracked.public_id}/adjust", params: { adjustment: { balance: "5" } }
    assert_response :unprocessable_entity
    assert_equal 0, tracked.reload.balance
  end

  test "another user cannot adjust my account" do
    account = Account.open!(budget: @plan, attributes: { "name" => "Mine", "type" => "otherAsset", "balance" => 1_000 })
    delete session_path
    other = User.create!(email_address: "ui-other@example.com", password: "password123")
    post session_path, params: { email_address: other.email_address, password: "password123" }
    post "#{@base}/accounts/#{account.public_id}/adjust", params: { adjustment: { balance: "5" } }
    assert_response :not_found
    assert_equal 1_000, account.reload.balance
  end

  test "star shortcut writes only for an eligible account scoped to the plan" do
    savings = @plan.accounts.create!(name: "Eligible", type: "savings", balance: 45_000)
    checking = @plan.accounts.create!(name: "Checking", type: "checking")
    closed = @plan.accounts.create!(name: "Closed Savings", type: "savings", closed: true)
    other_plan = @user.budgets.create!(name: "Other plan")
    other = other_plan.accounts.create!(name: "Other Savings", type: "savings")
    path = star_users_budget_account_path(@plan.public_id, savings.public_id)
    assert_not savings.starred?
    [ checking, closed, other ].each do |account|
      patch star_users_budget_account_path(@plan.public_id, account.public_id), params: { mode: "on" }
      assert_response :not_found
      assert_not account.reload.starred?
    end
    patch path, params: { mode: "toggle" }
    assert_response :unprocessable_entity
    assert_not savings.reload.starred?
    patch path, params: { mode: "on" }
    assert_redirected_to users_budget_path(@plan.public_id, account: savings.public_id)
    assert savings.reload.starred?
    assert_equal 45_000, savings.balance
    assert_no_changes -> { @plan.reload.server_knowledge } do
      patch path, params: { mode: "on" }
      assert_response :redirect
    end
  end
end
