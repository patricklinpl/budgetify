require "test_helper"

# #405: balance changes and closing for on-budget accounts.
class AccountOnBudgetAdjustCloseTest < ActionDispatch::IntegrationTest
  CLOSE_TEXT = "Before you can close this account, the balance will have to be zeroed out. An adjustment transaction will be created for %s.".freeze
  REMOVED_TEXT = "The money in this account will be removed from your plan. If you would like to keep it in your plan, you can transfer it to another account before closing this one.".freeze

  setup do
    Rails.cache.clear
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    @headers = { "Authorization" => "Bearer #{token}" }
    @plan = PlanLifecycle.create_plan(@user, name: "Household")
    @base = "/users/budgets/#{@plan.public_id}"
    @checking = open_account("Checking", "checking", 1_000_000)
    @savings = open_account("Savings", "savings", 250_000)
  end

  teardown { Rails.cache.clear }

  test "[reference] 250.00 to 200.00 writes a categorized outflow and lowers Ready to Assign by 50.00" do
    assert_equal 1_250_000, ready_to_assign
    assert_difference -> { rows(@savings).count }, 1 do
      adjust(@savings, "200.00")
    end
    assert_redirected_to "#{@base}?account=#{@savings.public_id}"
    row = rows(@savings).order(:id).last
    assert_equal [ -50_000, Account::ADJUSTMENT_PAYEE_NAME, "Inflow: Ready to Assign", Date.current, "cleared", true ],
      [ row.amount, row.payee.name, row.category.name, row.date, row.cleared, row.approved ]
    assert_nil row.memo
    assert_equal 200_000, @savings.reload.balance
    assert_equal 1_200_000, ready_to_assign
  end

  test "raising a balance writes an inflow to Ready to Assign" do
    adjust(@savings, "300")
    assert_equal 50_000, rows(@savings).order(:id).last.amount
    assert_equal [ 300_000, 1_300_000 ], [ @savings.reload.balance, ready_to_assign ]
  end

  test "[engineering] the same balance, and a double submit, write one row or none" do
    assert_no_difference(-> { Transaction.count }) { adjust(@savings, "250.00") }
    assert_difference -> { Transaction.count }, 1 do
      2.times { adjust(@savings, "200.00") }
    end
    assert_equal 200_000, @savings.reload.balance
  end

  test "uncleared rows count: the adjustment is measured from the working balance and is cleared" do
    add_row(@savings, -30_000, cleared: "uncleared")
    adjust(@savings, "200.00")
    row = rows(@savings).order(:id).last
    assert_equal [ -20_000, "cleared" ], [ row.amount, row.cleared ]
    assert_equal [ 200_000, 230_000, -30_000 ], @savings.reload.then { |a| [ a.balance, a.cleared_balance, a.uncleared_balance ] }
  end

  test "[engineering] Undo and Redo of an on-budget adjustment" do
    adjust(@savings, "200.00")
    post users_budget_undo_path(@plan.public_id)
    assert_equal [ 250_000, 1_250_000, 1 ], [ @savings.reload.balance, ready_to_assign, rows(@savings).count ]
    post users_budget_redo_path(@plan.public_id)
    assert_equal [ 200_000, 1_200_000, 2 ], [ @savings.reload.balance, ready_to_assign, rows(@savings).count ]
  end

  test "a tracking balance change has an empty memo, no category and no Undo step" do
    house = open_account("House", "otherAsset", 500_000)
    assert_no_difference -> { UndoStep.count } do
      adjust(house, "450")
    end
    row = rows(house).order(:id).last
    assert_equal [ -50_000, nil, nil ], [ row.amount, row.memo, row.category_id ]
    assert_equal 1_250_000, ready_to_assign
  end

  test "[reference] closing 200.00 takes Ready to Assign from 1,200.00 to 1,000.00 and reopens at 0.00" do
    adjust(@savings, "200.00")
    assert_no_difference -> { UndoStep.count } do
      close(@savings, shown: 200_000)
    end
    assert_redirected_to "#{@base}/accounts/#{@savings.public_id}/edit"
    row = rows(@savings).order(:id).last
    assert_equal [ -200_000, "Closed Account", "Inflow: Ready to Assign", "cleared", true ],
      [ row.amount, row.memo, row.category.name, row.cleared, row.approved ]
    assert_equal [ true, 0, 1_000_000 ], [ @savings.reload.closed, @savings.balance, ready_to_assign ]

    post "#{@base}/accounts/#{@savings.public_id}/reopen"
    assert_equal [ false, 0, 1_000_000 ], [ @savings.reload.closed, @savings.balance, ready_to_assign ]
  end

  test "[reference] closing at zero writes nothing and shows no dialog" do
    empty = open_account("Empty", "cash", 0)
    get edit_path(empty)
    assert_select "dialog#dlg-close-account", false
    assert_select "form[action=?] input[name=shown_balance][value='0']", "#{@base}/accounts/#{empty.public_id}/close"
    assert_no_difference -> { Transaction.count } do
      close(empty, shown: 0)
    end
    assert empty.reload.closed
  end

  test "[reference] the confirmation text for money in an on-budget account; rendering it and cancelling writes nothing" do
    assert_no_difference -> { Transaction.count } do
      get edit_path(@savings)
    end
    assert_select "dialog#dlg-close-account .dialog__body p", CLOSE_TEXT % "-$250.00"
    assert_select "dialog#dlg-close-account .dialog__body p", REMOVED_TEXT
    assert_select "dialog#dlg-close-account form[method=dialog] button", "Cancel"
    assert_select "dialog#dlg-close-account input[name=shown_balance][value=?]", "250000"
    assert_not @savings.reload.closed
  end

  test "[reference] a tracking account gets the first sentence only; [inferred] so does a card in debt" do
    house = open_account("House", "otherAsset", 3_500_000)
    get edit_path(house)
    assert_select "dialog#dlg-close-account .dialog__body p", count: 1, text: CLOSE_TEXT % "-$3,500.00"
    card = open_account("Card", "creditCard", -100_000)
    get edit_path(card)
    assert_select "dialog#dlg-close-account .dialog__body p", count: 1, text: CLOSE_TEXT % "$100.00"
  end

  test "the confirmation uses the plan's currency format" do
    format, _ = CurrencyFormat.build({ "currency_symbol" => "€" }, base: @plan.currency_format)
    @plan.update!(currency_format: format.storage_json)
    get edit_path(@savings)
    assert_select "dialog#dlg-close-account .dialog__body p", CLOSE_TEXT % "-€250.00"
  end

  test "[reference] the field label and helper text" do
    get edit_path(@savings)
    assert_select "label[for=adjustment_balance]", "Working Balance"
    assert_select "input#adjustment_balance[value='250.00']"
    assert_select "#adjustment_balance-hint", "An adjustment transaction will be created automatically if you change this amount."
    house = open_account("House", "otherAsset", 500_000)
    get edit_path(house)
    assert_select "label[for=adjustment_balance]", "Today's Balance"
    assert_select "#adjustment_balance-hint", "An adjustment transaction will be created automatically if you change this amount."
  end

  test "[engineering] a stale close is refused with 422 and shows the new amount" do
    add_row(@savings, 50_000)
    assert_no_difference -> { Transaction.count } do
      close(@savings, shown: 250_000)
    end
    assert_response :unprocessable_entity
    assert_select ".plan-settings__errors", /It is now \$300\.00/
    assert_select "dialog#dlg-close-account .dialog__body p", CLOSE_TEXT % "-$300.00"
    assert_not @savings.reload.closed
  end

  test "[engineering] a close without a shown balance cannot write an adjustment" do
    assert_no_difference -> { Transaction.count } do
      post "#{@base}/accounts/#{@savings.public_id}/close"
    end
    assert_response :unprocessable_entity
    assert_not @savings.reload.closed
  end

  test "[engineering] a close that became nonzero behind a zero page is refused" do
    empty = open_account("Empty", "cash", 0)
    add_row(empty, 10_000)
    close(empty, shown: 0)
    assert_response :unprocessable_entity
    assert_not empty.reload.closed
  end

  test "[engineering] a double submit of the close form writes one row" do
    assert_difference -> { Transaction.count }, 1 do
      2.times do
        close(@savings, shown: 250_000)
        assert_redirected_to "#{@base}/accounts/#{@savings.public_id}/edit"
      end
    end
  end

  test "the adjustment and the close are one database transaction" do
    @savings.define_singleton_method(:update!) { |*| raise ActiveRecord::RecordInvalid, self }
    assert_no_difference -> { Transaction.count } do
      assert_raises(ActiveRecord::RecordInvalid) { @savings.close! }
    end
    assert_equal [ false, 250_000 ], [ @savings.reload.closed, @savings.balance ]
  end

  test "[engineering] a closed on-budget account refuses a balance change" do
    close(@savings, shown: 250_000)
    assert_no_difference -> { Transaction.count } do
      adjust(@savings, "10")
    end
    assert_response :unprocessable_entity
    assert_select ".plan-settings__errors", /Reopen it before changing its balance/
  end

  test "[engineering] an older Undo step on the account still works after it is closed" do
    adjust(@savings, "200.00")
    close(@savings, shown: 200_000)
    post users_budget_undo_path(@plan.public_id)
    @savings.reload
    assert_equal [ true, 50_000, 1_050_000 ], [ @savings.closed, @savings.balance, ready_to_assign ]
    assert_equal rows(@savings).sum(:amount), @savings.balance
    post users_budget_redo_path(@plan.public_id)
    assert_equal [ 0, 1_000_000 ], [ @savings.reload.balance, ready_to_assign ]
  end

  test "a card in debt set to 0.00 leaves Ready to Assign alone" do
    card = open_account("Card", "creditCard", -100_000)
    before = ready_to_assign
    get edit_path(card)
    assert_select "input#adjustment_balance[value='-100.00']"
    adjust(card, "0.00")
    row = rows(card).order(:id).last
    assert_equal [ 100_000, "Inflow: Ready to Assign" ], [ row.amount, row.category.name ]
    assert_equal [ 0, before ], [ card.reload.balance, ready_to_assign ]
  end

  test "a card in debt set to +50.00 raises Ready to Assign by the part above zero" do
    card = open_account("Card", "creditCard", -100_000)
    before = ready_to_assign
    adjust(card, "50.00")
    assert_equal [ 50_000, before + 50_000 ], [ card.reload.balance, ready_to_assign ]
  end

  test "a card in debt closes with one adjustment and no Ready to Assign change" do
    card = open_account("Card", "creditCard", -100_000)
    before = ready_to_assign
    close(card, shown: -100_000)
    assert_equal [ true, 0, before ], [ card.reload.closed, card.balance, ready_to_assign ]
    assert_equal "Closed Account", rows(card).order(:id).last.memo
  end

  test "a card above zero closes and takes the part above zero out of Ready to Assign" do
    card = open_account("Card", "creditCard", -100_000)
    adjust(card, "50.00")
    before = ready_to_assign
    get edit_path(card)
    assert_select "dialog#dlg-close-account .dialog__body p", REMOVED_TEXT
    close(card, shown: 50_000)
    assert_equal [ true, 0, before - 50_000 ], [ card.reload.closed, card.balance, ready_to_assign ]
  end

  test "[reference] a line of credit is set to 0.00, closes with no row, and keeps its payment category" do
    line = open_account("Line", "lineOfCredit", -100_000)
    category = line.ensure_payment_category!
    before = ready_to_assign
    adjust(line, "0.00")
    assert_equal [ 0, before ], [ line.reload.balance, ready_to_assign ]
    assert_no_difference -> { Transaction.count } do
      close(line, shown: 0)
    end
    assert line.reload.closed
    assert_not category.reload.deleted
  end

  test "[reference] money left in a card's payment category stays there after the close" do
    card = open_account("Card", "creditCard", -100_000)
    category = card.ensure_payment_category!
    month_category = category.month_categories.find_or_initialize_by(month: Date.current.beginning_of_month)
    month_category.update!(budgeted: 40_000)
    close(card, shown: -100_000)
    assert_equal 40_000, month_category.reload.budgeted
    assert_not category.reload.deleted
    assert_not category.hidden
  end

  test "another user's account is a 404 for both forms" do
    other = User.create!(email_address: "adjust-close-other@example.com", password: "password123")
    theirs = Account.open!(budget: other.budgets.create!(name: "Theirs"), attributes: { "name" => "Secret", "type" => "savings", "balance" => 10_000 })
    assert_no_difference -> { Transaction.count } do
      [ "#{@base}/accounts/#{theirs.public_id}", "/users/budgets/#{theirs.budget.public_id}/accounts/#{theirs.public_id}" ].each do |path|
        post "#{path}/adjust", params: { adjustment: { balance: "5" } }
        assert_response :not_found
        post "#{path}/close", params: { shown_balance: 10_000 }
        assert_response :not_found
      end
    end
    assert_equal [ false, 10_000 ], [ theirs.reload.closed, theirs.balance ]
  end

  test "[engineering] v1 PATCH sets an on-budget balance and closes an on-budget account" do
    patch_api(@savings, balance: 200_000)
    assert_response :ok
    assert_equal 200_000, response.parsed_body.dig("data", "account", "balance")
    assert_equal 1_200_000, ready_to_assign
    patch_api(@savings, closed: true)
    assert_response :ok
    assert_equal [ true, 0 ], response.parsed_body.dig("data", "account").values_at("closed", "balance")
    assert_equal 1_000_000, ready_to_assign
    patch_api(@savings, balance: 10_000)
    assert_response :unprocessable_entity
    patch_api(@savings, closed: false)
    assert_equal [ false, 0 ], response.parsed_body.dig("data", "account").values_at("closed", "balance")
  end

  test "v1 PATCH keeps its 401 and 404 envelopes" do
    patch "/v1/plans/#{@plan.public_id}/accounts/#{@savings.public_id}", params: { account: { closed: true } }, as: :json, headers: { "Authorization" => "Bearer nope" }
    assert_response :unauthorized
    assert_equal "not_authorized", response.parsed_body.dig("error", "name")
    patch "/v1/plans/#{@plan.public_id}/accounts/#{SecureRandom.uuid}", params: { account: { balance: 1 } }, as: :json, headers: @headers
    assert_response :not_found
    assert_equal "404.2", response.parsed_body.dig("error", "id")
    assert_equal [ false, 250_000 ], [ @savings.reload.closed, @savings.balance ]
  end

  UNROUNDED = { 250_005 => "250.01", 1_234_567 => "1234.57", -100_001 => "-100.00", 4 => "0.00" }.freeze

  UNROUNDED.each do |milliunits, text|
    { "savings" => "on-budget", "otherAsset" => "tracking", "autoLoan" => "loan" }.each do |type, kind|
      test "an unchanged save of #{milliunits} milliunits on a #{kind} account writes nothing" do
        account, balance = unrounded_account(type, milliunits)
        get edit_path(account)
        assert_select "form[action$='/adjust'] input[type=hidden][name=shown_balance][value=?]", balance.to_s
        prefilled = css_select("input#adjustment_balance").first["value"]
        assert_equal text, prefilled.delete("$,")
        assert_no_difference -> { Transaction.count } do
          adjust(account, prefilled, shown: balance)
        end
        assert_redirected_to "#{@base}?account=#{account.public_id}"
        assert_equal "Balance unchanged.", flash[:notice]
        assert_equal balance, account.reload.balance
      end

      test "a changed amount from #{milliunits} milliunits on a #{kind} account lands on the target" do
        account, balance = unrounded_account(type, milliunits)
        assert_difference -> { rows(account).count }, 1 do
          adjust(account, "321.09", shown: balance)
        end
        assert_equal "Balance adjusted.", flash[:notice]
        assert_equal(type == "autoLoan" ? -321_090 : 321_090, account.reload.balance)
      end
    end
  end

  test "a page left open while the balance moved writes nothing when saved unchanged" do
    add_row(@savings, 50_000)
    assert_no_difference -> { Transaction.count } do
      adjust(@savings, "250.00", shown: 250_000)
    end
    assert_equal "Balance unchanged.", flash[:notice]
    assert_equal 300_000, @savings.reload.balance
  end

  test "a page left open while the balance moved sets a newly typed amount" do
    add_row(@savings, 50_000)
    adjust(@savings, "260.00", shown: 250_000)
    assert_equal 260_000, @savings.reload.balance
  end

  test "a missing or malformed shown balance means no unchanged check" do
    [ nil, "", "abc", "250000.5" ].each do |shown|
      add_row(@savings, 250_005 - @savings.reload.balance)
      assert_difference -> { rows(@savings).count }, 1 do
        adjust(@savings, "250.01", shown: shown)
      end
      assert_equal 250_010, @savings.reload.balance
    end
  end

  test "a refused entry keeps the typed text and carries the current balance" do
    add_row(@savings, 50_005)
    adjust(@savings, "12.345", shown: 250_000)
    assert_response :unprocessable_entity
    assert_select "input#adjustment_balance[value='12.345']"
    assert_select "form[action$='/adjust'] input[name=shown_balance][value='300005']"
  end

  test "v1 PATCH refuses a balance whose difference does not fit in 64 bits" do
    add_row(@savings, -500_000)
    assert_no_difference -> { Transaction.count } do
      patch_api(@savings, balance: 2**63 - 1)
    end
    assert_response :unprocessable_entity
    assert_equal "unprocessable_entity", response.parsed_body.dig("error", "name")
    assert_match "too large to record", response.parsed_body.dig("error", "detail")
    assert_equal(-250_000, @savings.reload.balance)
  end

  test "v1 PATCH refuses a balance whose cleared balance would not fit in 64 bits" do
    add_row(@savings, 250_000)
    add_row(@savings, -500_000, cleared: "uncleared")
    before = @savings.reload.then { |a| [ a.balance, a.cleared_balance, a.uncleared_balance ] }
    assert_equal [ 0, 500_000, -500_000 ], before
    assert_no_difference -> { Transaction.count } do
      patch_api(@savings, balance: 9223372036854775807)
    end
    assert_response :unprocessable_entity
    assert_match "too large to record", response.parsed_body.dig("error", "detail")
    assert_equal before, @savings.reload.then { |a| [ a.balance, a.cleared_balance, a.uncleared_balance ] }
  end

  test "a string adjustment parameter is treated as an empty amount" do
    assert_no_difference -> { Transaction.count } do
      post "#{@base}/accounts/#{@savings.public_id}/adjust", params: { adjustment: "x" }
    end
    assert_response :unprocessable_entity
    assert_select "#adjustment_balance"
    assert_match "Enter the new balance as a number such as 1000.00 or -50.25.", response.body
    assert_equal 250_000, @savings.reload.balance
  end

  test "the form refuses a balance whose difference does not fit in 64 bits" do
    @savings.update_column(:balance, -(2**63) + 1000)
    assert_no_difference -> { Transaction.count } do
      adjust(@savings, "100.00")
    end
    assert_response :unprocessable_entity
    assert_select ".plan-settings__errors", /too large to record/
    assert_equal(-(2**63) + 1000, @savings.reload.balance)
  end

  test "reopening at zero says so" do
    close(@savings, shown: 250_000)
    post "#{@base}/accounts/#{@savings.public_id}/reopen"
    assert_equal "Account reopened at zero.", flash[:notice]
  end

  test "reopening with money in the account does not claim zero" do
    adjust(@savings, "200.00")
    close(@savings, shown: 200_000)
    post users_budget_undo_path(@plan.public_id)
    post "#{@base}/accounts/#{@savings.public_id}/reopen"
    assert_equal 50_000, @savings.reload.balance
    assert_equal "Account reopened.", flash[:notice]
  end

  private
    def unrounded_account(type, shown_milliunits)
      balance = type == "autoLoan" ? -shown_milliunits : shown_milliunits
      attributes = { "name" => "Odd", "type" => type, "balance" => balance }
      attributes.merge!("interest_rate" => 5, "minimum_payment" => 100_000) if type == "autoLoan"
      [ Account.open!(budget: @plan, attributes: attributes), balance ]
    end

    def open_account(name, type, balance)
      Account.open!(budget: @plan, attributes: { "name" => name, "type" => type, "balance" => balance })
    end

    def rows(account) = account.transactions.not_deleted

    def add_row(account, amount, cleared: "cleared")
      TransactionWriter.new(@plan).persist_new!(@plan.transactions.new(account: account, date: Date.current, amount: amount, cleared: cleared, approved: true))
    end

    def edit_path(account) = "#{@base}/accounts/#{account.public_id}/edit"

    def adjust(account, balance, shown: nil)
      post "#{@base}/accounts/#{account.public_id}/adjust", params: { adjustment: { balance: balance }, shown_balance: shown }.compact
    end

    def close(account, shown:)
      post "#{@base}/accounts/#{account.public_id}/close", params: { shown_balance: shown }
    end

    def patch_api(account, **fields)
      patch "/v1/plans/#{@plan.public_id}/accounts/#{account.public_id}", params: { account: fields }, headers: @headers, as: :json
    end

    def ready_to_assign
      get "/v1/plans/#{@plan.public_id}/months/current", headers: @headers
      response.parsed_body.dig("data", "month", "to_be_budgeted")
    end
end
