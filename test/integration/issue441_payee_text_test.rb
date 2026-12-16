require "test_helper"

# #441 One reading of transfer payee text in every editor, and the stale check
# of the two split editors (#414). All of it is [engineering].
class Issue441PayeeTextTest < ActionDispatch::IntegrationTest
  TEXTS = [ "To/FromSavings", "To/From  Savings", "To/From\tSavings", "To/From Savings" ].freeze

  setup do
    Rails.cache.clear
    travel_to Date.new(2026, 12, 16)
    @user = User.create!(email_address: "payee441@example.test", password: "password123")
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Payee plan")
    @checking = open_account("Checking", "checking", 2_000_000)
    @savings = open_account("Savings", "savings", 2_000_000)
    @category = @plan.categories.not_deleted.where(internal: false, payment_account_id: nil).order(:id).first
    writer = TransactionWriter.new(@plan)
    @transaction = writer.persist_new!(writer.build("date" => Date.current.iso8601, "amount" => -30_000, "account_id" => @checking.public_id))
    @scheduled = @plan.scheduled_transactions.create!(account: @checking, amount: -30_000, frequency: "monthly",
      date_first: Date.new(2027, 1, 15), date_next: Date.new(2027, 1, 15))
  end

  teardown do
    travel_back
    Rails.cache.clear
  end

  def open_account(name, type, balance)
    Account.open!(budget: @plan, attributes: { "name" => name, "type" => type, "balance" => balance })
  end

  def split_url(kind)
    if kind == :transaction
      users_budget_account_transaction_split_path(@plan.public_id, @checking.public_id, @transaction.public_id)
    else
      users_budget_account_scheduled_transaction_split_path(@plan.public_id, @checking.public_id, @scheduled.public_id)
    end
  end

  def row(payee: "", category: nil, outflow: "30", memo: "")
    { payee: payee, category_id: category&.public_id.to_s, memo: memo, outflow: outflow, inflow: "" }
  end

  def save_split(kind, *rows, total: "30", action: "save", **extra)
    patch split_url(kind), params: { split_action: action, split: { outflow: total, inflow: "", rows: rows.each_with_index.to_h { |r, i| [ i.to_s, r ] } } }.merge(extra)
  end

  def lines(kind)
    kind == :transaction ? @transaction.reload.sub_transactions.not_deleted.order(:id).to_a : @scheduled.reload.lines.to_a
  end

  def shown_fingerprint(kind)
    get "#{split_url(kind)}/edit"
    assert_response :success
    css_select("input[name=fingerprint]").first["value"]
  end

  TEXTS.each do |text|
    test "the register reads #{text.inspect} as a transfer" do
      post users_budget_account_transactions_path(@plan.public_id, @checking.public_id),
        params: { transaction: { date: Date.current.iso8601, payee: text, category_id: "", memo: "", outflow: "5.00", inflow: "" } }
      assert_response :redirect
      assert_equal @savings.id, @checking.transactions.not_deleted.order(:id).last.transfer_account_id
    end

    test "the schedule editor reads #{text.inspect} as a transfer" do
      post users_budget_account_scheduled_transactions_path(@plan.public_id, @checking.public_id),
        params: { scheduled_transaction: { date: "2027-01-20", frequency: "monthly", payee: text, category_id: "", memo: "", outflow: "5.00", inflow: "" } }
      assert_response :redirect
      assert_equal @savings.id, @plan.scheduled_transactions.order(:id).last.transfer_account_id
    end

    [ :transaction, :scheduled_transaction ].each do |kind|
      test "the #{kind} split editor reads #{text.inspect} as a split transfer" do
        save_split kind, row(payee: text)
        assert_response :redirect
        assert_equal [ @savings.id ], lines(kind).map(&:transfer_account_id)
      end
    end

    test "payee combine refuses the target name #{text.inspect}" do
      a, b = %w[Alpha Bravo].map { |name| @plan.payees.create!(name: name) }
      post combine_users_budget_payees_path(@plan.public_id), params: { payee_ids: [ a.public_id, b.public_id ], name: text }
      assert_response :unprocessable_entity
      assert_select "*", text: /A payee name cannot start with "To\/From"/
      assert_equal [ false, false ], [ a, b ].map { |payee| payee.reload.deleted }
    end

    test "payee renaming refuses #{text.inspect}" do
      payee = @plan.payees.create!(name: "Alpha")
      patch users_budget_payee_path(@plan.public_id, payee.public_id), params: { payee: { name: text } }
      assert_response :unprocessable_entity
      assert_equal "Alpha", payee.reload.name
    end
  end

  test "a suggested category is dropped for payee text with the prefix and no space" do
    payee = @plan.payees.create!(name: "To/Fromage")
    writer = TransactionWriter.new(@plan)
    writer.persist_new!(writer.build("date" => Date.current.iso8601, "amount" => -1_000, "account_id" => @checking.public_id,
      "payee_id" => payee.public_id, "category_id" => @category.public_id))
    post users_budget_account_transactions_path(@plan.public_id, @checking.public_id),
      params: { transaction: { date: Date.current.iso8601, payee: "To/Fromage", category_id: @category.public_id, category_choice: "suggested", memo: "", outflow: "5.00", inflow: "" } }
    assert_response :unprocessable_entity
    assert_select "#transaction_category_id option[value=?][selected]", @category.public_id, count: 0
  end

  test "an existing payee with a prefixed name can still be combined away" do
    a = @plan.payees.create!(name: "To/FromSavings")
    b = @plan.payees.create!(name: "Bravo")
    post combine_users_budget_payees_path(@plan.public_id), params: { payee_ids: [ a.public_id, b.public_id ], name: "Bravo" }
    assert_response :redirect
    assert a.reload.deleted
    assert_not b.reload.deleted
  end

  [ :transaction, :scheduled_transaction ].each do |kind|
    test "#{kind}: an unchanged ordinary payee named To/Fromage stays ordinary" do
      store_line kind, @plan.payees.create!(name: "To/Fromage")
      get "#{split_url(kind)}/edit"
      assert_select "#split_rows_0_payee[value=?]", "To/Fromage"
      assert_select "#split_rows_0_category_id:not([disabled])"
      assert_select "[data-transfer-payee-kept-value=?]", "To/Fromage"
      save_split kind, row(payee: "To/Fromage", category: @category, memo: "edited")
      assert_response :redirect
      line = lines(kind).sole
      assert_equal [ "To/Fromage", nil, @category.id, "edited" ], [ line.payee.name, line.transfer_account_id, line.category_id, line.memo ]
    end

    test "#{kind}: an unchanged ordinary payee stays ordinary even when its text names an account" do
      store_line kind, @plan.payees.create!(name: "To/FromSavings")
      save_split kind, row(payee: "To/FromSavings", category: @category)
      assert_response :redirect
      assert_nil lines(kind).sole.transfer_account_id
    end

    test "#{kind}: changed text with the prefix and no matching account is refused" do
      store_line kind, @plan.payees.create!(name: "To/Fromage")
      save_split kind, row(payee: "To/FromNowhere")
      assert_response :unprocessable_entity
      assert_includes response.body, "There is no other open account with that name."
      assert_equal [ nil ], lines(kind).map(&:transfer_account_id)
    end

    test "#{kind}: Payment: text in a split line is an ordinary payee" do
      save_split kind, row(payee: "Payment:Savings", category: @category)
      assert_response :redirect
      assert_equal [ [ "Payment:Savings", nil ] ], lines(kind).map { |line| [ line.payee.name, line.transfer_account_id ] }
    end

    message = kind == :transaction ? "This transaction changed since the page was loaded." : "This scheduled transaction changed since the page was loaded."

    test "#{kind}: a save from a fresh editor is accepted and the same form sent again is refused" do
      shown = shown_fingerprint(kind)
      save_split kind, row(category: @category, memo: "first"), fingerprint: shown
      assert_response :redirect
      saved = lines(kind).map(&:attributes)
      save_split kind, row(category: @category, memo: "second"), fingerprint: shown
      assert_response :unprocessable_entity
      assert_select ".plan-settings__errors p", text: "#{message} Open it again to see the current version."
      assert_select ".plan-settings__errors a[href=?]", "#{split_url(kind)}/edit", text: "Open it again"
      assert_select "#split_rows_0_memo[value=second]"
      assert_select "input[name=fingerprint][value=?]", shown
      assert_equal saved, lines(kind).map(&:attributes)
    end

    test "#{kind}: a save is refused after the amount changed in another tab" do
      shown = shown_fingerprint(kind)
      record = kind == :transaction ? @transaction : @scheduled
      record.update!(amount: -40_000)
      save_split kind, row(category: @category), fingerprint: shown
      assert_response :unprocessable_entity
      assert_includes response.body, message
      assert_equal(-40_000, record.reload.amount)
      assert_empty lines(kind)
    end

    test "#{kind}: a save is refused after a line's memo changed in another tab" do
      store_line kind, nil
      shown = shown_fingerprint(kind)
      lines(kind).first.update!(memo: "other tab")
      save_split kind, row(category: @category, memo: "mine"), fingerprint: shown
      assert_response :unprocessable_entity
      assert_equal [ "other tab" ], lines(kind).map(&:memo)
    end

    %w[add_row update_total adjust].each do |action|
      test "#{kind}: #{action} carries the first fingerprint along" do
        shown = shown_fingerprint(kind)
        (kind == :transaction ? @transaction : @scheduled).update!(amount: -40_000)
        save_split kind, row(category: @category), action: action, fingerprint: shown
        assert_response :ok
        assert_select "input[name=fingerprint][value=?]", shown
      end
    end

    test "#{kind}: a mismatch carries the first fingerprint along" do
      shown = shown_fingerprint(kind)
      save_split kind, row(category: @category, outflow: "10"), fingerprint: shown
      assert_response :unprocessable_entity
      assert_select "input[name=fingerprint][value=?]", shown
    end

    [ "Épicerie", "Shop " ].each do |name|
      test "#{kind}: three saves with a changed memo keep the line's payee #{name.inspect}" do
        payee = @plan.payees.create!(name: name)
        store_line kind, payee
        count = @plan.payees.count
        %w[one two three].each do |memo|
          save_split kind, row(payee: name, category: @category, memo: memo), fingerprint: shown_fingerprint(kind)
          assert_response :redirect
          assert_equal [ [ payee.id, memo ] ], lines(kind).map { |line| [ line.payee_id, line.memo ] }
        end
        assert_equal count, @plan.payees.count
        assert_equal name, payee.reload.name
      end
    end

    test "#{kind}: a save is refused after the line's payee was renamed in another tab" do
      payee = @plan.payees.create!(name: "Cafe")
      store_line kind, payee
      shown = shown_fingerprint(kind)
      payee.update!(name: "Bistro")
      save_split kind, row(payee: "Cafe", category: @category), fingerprint: shown
      assert_response :unprocessable_entity
      assert_includes response.body, message
      assert_equal [ payee.id ], lines(kind).map(&:payee_id)
      assert_not @plan.payees.exists?(name: "Cafe")
    end

    test "#{kind}: a save is refused after the line's transfer account was renamed in another tab" do
      other = open_account("Reserve", "savings", 0)
      save_split kind, row(payee: "To/From Savings")
      assert_response :redirect
      shown = shown_fingerprint(kind)
      @savings.update!(name: "Vault")
      other.update!(name: "Savings")
      save_split kind, row(payee: "To/From Savings", memo: "mine"), fingerprint: shown
      assert_response :unprocessable_entity
      assert_includes response.body, message
      assert_equal [ [ @savings.id, "" ] ], lines(kind).map { |line| [ line.transfer_account_id, line.memo.to_s ] }
    end

    test "#{kind}: a form without a fingerprint is accepted" do
      save_split kind, row(category: @category)
      assert_response :redirect
      assert_equal [ @category.id ], lines(kind).map(&:category_id)
    end
  end

  test "a payee whose stored name has the prefix can be saved without changing its name" do
    payee = @plan.payees.create!(name: "To/Fromage")
    patch users_budget_payee_path(@plan.public_id, payee.public_id), params: { payee: { name: "To/Fromage" } }
    assert_response :redirect
    assert_equal "To/Fromage", payee.reload.name
  end

  test "Payment: is offered for a loan that shares its name with another account" do
    loan = open_account("Auto", "autoLoan", -5_000_000)
    other = open_account("Car", "savings", 0)
    loan.update_column(:name, "Car")
    pages = {
      new_users_budget_account_transaction_path(@plan.public_id, @checking.public_id) => "transaction",
      new_users_budget_account_scheduled_transaction_path(@plan.public_id, @checking.public_id) => "scheduled_transaction"
    }
    pages.each_key do |path|
      get path
      assert_response :success
      labels = JSON.parse(css_select("[data-transfer-payee-labels-value]").first["data-transfer-payee-labels-value"])
      assert labels.key?("Payment: Car"), path
      assert_not labels.key?("To/From Car"), path
    end

    # A refused save shows the form again, with Category off for that text.
    post users_budget_account_transactions_path(@plan.public_id, @checking.public_id),
      params: { transaction: { date: Date.current.iso8601, payee: "Payment: Car", category_id: "", memo: "", outflow: "5.00", inflow: "5.00" } }
    assert_response :unprocessable_entity
    assert_select "#transaction_category_id[disabled]"

    loan.update_column(:name, "Twin")
    second = open_account("Second", "autoLoan", -5_000_000)
    second.update_column(:name, "Twin")
    get pages.keys.first
    labels = JSON.parse(css_select("[data-transfer-payee-labels-value]").first["data-transfer-payee-labels-value"])
    assert_not labels.key?("Payment: Twin")
    assert labels.key?("To/From #{other.name}")
  end

  [ [ "creditCard", "Credit Card Payments: Car" ], [ "autoLoan", nil ] ].each do |type, text|
    test "a stored transfer to the #{type} shows its own Category text when a card and a loan are both Car" do
      accounts = { "creditCard" => open_account("Card", "creditCard", 0), "autoLoan" => open_account("Loan", "autoLoan", -5_000_000) }
      accounts.each_value { |account| account.update_column(:name, "Car") }
      target = accounts[type].reload
      paired = target.loan? && target.paired_category
      text ||= paired ? "#{paired.category_group.name}: #{paired.name}" : "Category not needed"
      writer = TransactionWriter.new(@plan)
      posted = writer.persist_new!(writer.build("date" => Date.current.iso8601, "amount" => -50_000,
        "account_id" => @checking.public_id, "payee_id" => target.transfer_payee.public_id))
      scheduled = @plan.scheduled_transactions.create!(account: @checking, amount: -50_000, frequency: "monthly",
        date_first: Date.new(2027, 1, 15), date_next: Date.new(2027, 1, 15), transfer_account: target, payee: target.transfer_payee)

      [ edit_users_budget_account_transaction_path(@plan.public_id, @checking.public_id, posted.public_id),
        edit_users_budget_account_scheduled_transaction_path(@plan.public_id, @checking.public_id, scheduled.public_id) ].each do |path|
        get path
        assert_response :success
        assert_select "select[disabled] option[selected][data-transfer-payee-target=replacement]", { text: text }, path
      end
    end
  end

  def store_line(kind, payee)
    attributes = { amount: -30_000, payee: payee, category: @category }
    if kind == :transaction
      @transaction.sub_transactions.create!(attributes)
    else
      @scheduled.scheduled_sub_transactions.create!(attributes)
    end
  end
end
