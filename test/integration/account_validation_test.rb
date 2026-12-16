require "test_helper"

# #55 ACCT-VALID-01 and the tracked whole-cent repair gap (#70 FRM-02/FRM-05,
# PR #76 policy: displayed and stored values always agree). Every account
# money field takes whole cents under the shared currency rules
# (AssignedExpression); a fraction of a cent is refused, never rounded, with
# the typed text kept and the message beside its field, linked by
# aria-describedby, and nothing written.
class AccountValidationTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = @user.budgets.create!(name: "Household")
    @base = "/users/budgets/#{@plan.public_id}"
  end

  teardown { Rails.cache.clear }

  def written
    [ @plan.accounts.count, Transaction.count, @plan.categories.count ]
  end

  def assert_inline_error(id, pattern, kept: nil)
    assert_select "##{id}[aria-invalid=true][aria-describedby~=?]", "#{id}-err"
    assert_select ".field--invalid ##{id}-err.field__error:not([hidden])", pattern
    assert_select ".plan-settings__errors a[href=?]", "##{id}", pattern
    assert_select "input##{id}[value=?]", kept if kept
  end

  test "the blank add form gates Add account on the required nickname, type and balance" do
    get "#{@base}/accounts/new"
    assert_select "form[data-controller~=form][data-action*=?]", "input->form#update" do
      assert_select "button[type=submit][data-form-target=submit]", "Add account"
      assert_select "input#account_name[required]"
      assert_select "select#account_type[required]"
      assert_select "input#account_balance[required]"
    end
    # The balance is the shared currency field (#70), so the browser applies
    # the same whole-cent rules before anything is sent.
    assert_select ".field[data-controller=field][data-field-kind-value=currency] input#account_balance"
    assert_select "#account_balance_hint", /Whole cents only/
    assert_select ".field__error[hidden]", minimum: 3
    assert_select "[aria-invalid]", false
  end

  test "a balance with a fraction of a cent is refused inline, kept as typed, and nothing is written" do
    [ "1.234", "0.005", "-50.255", "$1,000.001", "10/3" ].each do |text|
      assert_no_changes -> { written } do
        post "#{@base}/accounts", params: { account: { name: "Cents", type: "checking", balance: text } }
      end
      assert_response :unprocessable_entity, text
      assert_inline_error "account_balance", /at most 2 decimal places \(whole cents\)/, kept: text
      assert_select "input#account_name[value=?]", "Cents"
      assert_select "select#account_type option[selected][value=checking]"
      assert_select "#account_name[aria-invalid]", false
    end
  end

  test "whole-cent balances are stored exactly as entered, including currency text and expressions" do
    {
      "1.23" => 1_230, "-50.25" => -50_250, "$1,000.50" => 1_000_500, "0" => 0,
      "10+5*2" => 20_000, " 12.3 " => 12_300
    }.each_with_index do |(text, milliunits), i|
      post "#{@base}/accounts", params: { account: { name: "Exact #{i}", type: "savings", balance: text } }
      account = @plan.accounts.find_by!(name: "Exact #{i}")
      assert_equal [ milliunits, [ milliunits ] ], [ account.balance, account.transactions.map(&:amount) ], text
    end
  end

  test "omitted and malformed fields are reported independently, all at once, each beside its field" do
    post "#{@base}/accounts", params: { account: { name: "", type: "", balance: "" } }
    assert_response :unprocessable_entity
    assert_inline_error "account_name", /account name/, kept: ""
    assert_inline_error "account_type", /account type/
    assert_inline_error "account_balance", /current balance as a number/, kept: ""

    {
      { name: "   ", type: "checking", balance: "5" } => %w[account_name],
      { name: "Ok", type: "bogus", balance: "5" } => %w[account_type],
      { name: "Ok", type: "checking", balance: "abc" } => %w[account_balance],
      { name: "", type: "checking", balance: "1.001" } => %w[account_name account_balance],
      { name: "Ok", type: "", balance: "1e3" } => %w[account_type account_balance],
      { name: "bad\u0000name", type: "", balance: "5" } => %w[account_name account_type]
    }.each do |params, ids|
      assert_no_changes -> { written } do
        post "#{@base}/accounts", params: { account: params }
      end
      assert_response :unprocessable_entity, params.inspect
      assert_select ".field--invalid .field__error:not([hidden])", ids.size
      ids.each { |id| assert_select "##{id}[aria-invalid=true]" }
      assert_select ".plan-settings__errors li a", ids.size
    end
  end

  test "an amount too large for the shared field is refused with its own message" do
    post "#{@base}/accounts", params: { account: { name: "Huge", type: "checking", balance: "1000000000" } }
    assert_response :unprocessable_entity
    assert_inline_error "account_balance", /too large/
  end

  test "loan money fields take whole cents and keep the sign rules" do
    base = { name: "Loan", type: "mortgage", balance: "10000", rate: "6", payment: "300", pair: "none", escrow_choice: "yes", escrow: "20" }
    {
      { balance: "10000.001" } => [ "account_balance", /whole cents/ ],
      { balance: "-5" } => [ "account_balance", /amount you owe/ ],
      { payment: "300.005" } => [ "account_payment", /whole cents/ ],
      { payment: "-1" } => [ "account_payment", /minimum monthly payment as a number/ ],
      { escrow: "20.001" } => [ "account_escrow", /whole cents/ ],
      { escrow: "-2" } => [ "account_escrow", /escrow amount as a number/ ],
      { rate: "abc" } => [ "account_rate", /interest rate/ ],
      { pair: "new", pair_name: "", pair_group: "" } => [ "account_pair_name", /The category name is required/ ]
    }.each do |overrides, (id, pattern)|
      assert_no_changes -> { written } do
        post "#{@base}/accounts", params: { account: base.merge(overrides) }
      end
      assert_response :unprocessable_entity, overrides.inspect
      assert_inline_error id, pattern
    end
    post "#{@base}/accounts", params: { account: base.merge(payment: "300.25", escrow: "20.10") }
    loan = @plan.accounts.find_by!(name: "Loan")
    assert_equal [ -10_000_000, 300_250, 20_100 ], [ loan.balance, loan.minimum_payment, loan.escrow ]
  end

  test "the tracking adjustment refuses a fraction of a cent inline and keeps the typed text" do
    home = Account.open!(budget: @plan, attributes: { "name" => "Home", "type" => "otherAsset", "balance" => 500_000 })
    path = "#{@base}/accounts/#{home.public_id}/adjust"
    get "#{@base}/accounts/#{home.public_id}/edit"
    assert_select "form[action=?][data-controller=form] .field[data-field-kind-value=currency] input#adjustment_balance", path
    assert_select "form[action=?] button[data-form-target=submit]", path, "Adjust balance"

    [ "450.005", "449.999", "abc" ].each do |text|
      assert_no_difference -> { Transaction.count } do
        post path, params: { adjustment: { balance: text } }
      end
      assert_response :unprocessable_entity
      assert_inline_error "adjustment_balance", text == "abc" ? /new balance as a number/ : /at most 2 decimal places/, kept: text
      assert_equal 500_000, home.reload.balance
    end
    post path, params: { adjustment: { balance: "$450.05" } }
    assert_equal 450_050, home.reload.balance
    assert_equal [ 500_000, -49_950 ], home.transactions.not_deleted.order(:id).map(&:amount)
  end

  test "the loan Today's balance and loan activity amounts refuse a fraction of a cent" do
    post "#{@base}/accounts", params: { account: { name: "Car", type: "autoLoan", balance: "1000", rate: "5", payment: "50", pair: "none" } }
    loan = @plan.accounts.find_by!(name: "Car")
    checking = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 900_000 })
    before = Transaction.count

    post "#{@base}/accounts/#{loan.public_id}/adjust", params: { adjustment: { balance: "950.005" } }
    assert_response :unprocessable_entity
    assert_inline_error "adjustment_balance", /whole cents/, kept: "950.005"
    post "#{@base}/accounts/#{loan.public_id}/adjust", params: { adjustment: { balance: "-1" } }
    assert_inline_error "adjustment_balance", /amount you owe/, kept: "-1"

    today = Date.current.iso8601
    post "#{@base}/accounts/#{loan.public_id}/loan_activity", params: { activity: { kind: "interest", amount: "2.005", date: today } }
    assert_response :unprocessable_entity
    assert_select ".plan-settings__errors", /above zero/
    post "#{@base}/accounts/#{loan.public_id}/loan_payment", params: { payment: { from_account_id: checking.public_id, amount: "10.001", date: today } }
    assert_response :unprocessable_entity
    assert_select ".plan-settings__errors", /above zero/
    assert_equal before, Transaction.count
    assert_equal(-1_000_000, loan.reload.balance)
  end

  test "edit refuses a blank nickname and an overlong note inline and writes nothing" do
    account = Account.open!(budget: @plan, attributes: { "name" => "Everyday", "type" => "checking", "balance" => 1_000 })
    path = "#{@base}/accounts/#{account.public_id}"
    get "#{path}/edit"
    assert_select "form[data-controller~=form] button[data-form-target=submit]", "Save account"

    patch path, params: { account: { name: " ", note: "x" * 2001 } }
    assert_response :unprocessable_entity
    assert_inline_error "account_name", /account name/
    assert_select ".field--invalid #account_note-err", /up to 2000 characters/
    assert_select "#account_note[aria-invalid=true]", text: "x" * 2001
    assert_equal [ "Everyday", nil ], [ account.reload.name, account.note ]
  end

  # A hidden escrow is disabled, so a browser never sends it; a no-JS or
  # scripted submission that does is ignored for every type but Mortgage.
  test "an escrow sent for a non-mortgage type is ignored on add and on edit" do
    post "#{@base}/accounts", params: { account: { name: "Plain", type: "checking", balance: "5", escrow_choice: "yes", escrow: "20.005" } }
    assert_equal [ 5_000, nil ], @plan.accounts.find_by!(name: "Plain").then { |a| [ a.balance, a.escrow ] }
    post "#{@base}/accounts", params: { account: { name: "Car", type: "autoLoan", balance: "1000", rate: "5", payment: "50", pair: "none", escrow_choice: "yes", escrow: "20.005" } }
    car = @plan.accounts.find_by!(name: "Car")
    assert_nil car.escrow

    mortgage = Account.open!(budget: @plan, attributes: { "name" => "Home", "type" => "mortgage", "balance" => -1_000_000,
      "interest_rate" => 5, "minimum_payment" => 100_000, "escrow" => 20_000 })
    patch "#{@base}/accounts/#{mortgage.public_id}", params: { account: { name: "Home", type: "autoLoan", rate: "5", payment: "100", escrow: "20.005" } }
    assert_redirected_to "#{@base}?account=#{mortgage.public_id}"
    assert_equal [ "autoLoan", nil ], [ mortgage.reload.type, mortgage.escrow ]
  end
end
