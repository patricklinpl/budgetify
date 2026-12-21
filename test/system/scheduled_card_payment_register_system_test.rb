require "application_system_test_case"

class ScheduledCardPaymentRegisterSystemTest < ApplicationSystemTestCase
  ROW = "tr.data-table__row:not(.data-table__row--scheduled)".freeze
  SCHEDULED = "tr.data-table__row--scheduled".freeze
  FIRST = Date.new(2027, 1, 1)
  NEXT = Date.new(2027, 2, 1)
  POSTED = Date.new(2026, 12, 15)

  test "show the scheduled card payment in both registers without changing ledger categories" do
    travel_to Time.zone.local(2026, 12, 15, 12) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Scheduled card payment proof")
      checking = Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 920_000 })
      visa = Account.open!(budget: plan, attributes: { "name" => "Visa", "type" => "creditCard", "balance" => 0 })
      assert_equal "Visa", visa.payment_category.name
      opening = plan.transactions.not_deleted.order(:id).map(&:attributes)
      ledger = -> { plan.transactions.not_deleted.where(opening_balance: false).order(:id) }
      route = ->(account) { users_budget_account_transactions_path(plan.public_id, account.public_id) }
      balances = -> { [ checking, visa ].map { |a| a.reload.values_at(:cleared_balance, :uncleared_balance, :balance) } }
      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit route.call(checking)
      settled_click_link "Add Scheduled"
      fill_in "Date", with: FIRST
      assert_selector "#scheduled_transaction_payee_options option[value='To/From Visa']", visible: :all
      fill_in "Payee", with: "To/From Visa"
      select "Monthly", from: "Repeats"
      fill_in "Memo", with: "Card payment fixture"
      find_field("Outflow").send_keys("10")
      assert_selector "#scheduled_transaction_category_id:disabled option:checked", exact_text: "Credit Card Payments: Visa", visible: :all
      proof("01-form")
      settled_click_button "Save", exact: true
      assert_text "Scheduled transaction saved."
      schedule = plan.scheduled_transactions.not_deleted.sole
      assert_equal [ FIRST, FIRST, "monthly", -10_000, nil, visa.id ], schedule.values_at(:date_first, :date_next, :frequency, :amount, :category_id, :transfer_account_id)
      assert_equal opening, plan.transactions.not_deleted.order(:id).map(&:attributes)
      assert_equal [ [ 920_000, 0, 920_000 ], [ 0, 0, 0 ] ], balances.call
      assert_selector "#{SCHEDULED} time[datetime='#{FIRST}']"
      assert_display(find(SCHEDULED), "Payment: Visa", "Credit Card Payments: Visa")
      proof("02-checking-before")
      visit route.call(visa)
      assert_no_selector SCHEDULED
      assert_no_text "Card payment fixture"
      assert_text "Working $0.00"
      proof("03-visa-before")
      visit route.call(checking)
      within(SCHEDULED) { settled_click_button "Enter Now" }
      assert_text "Entered the scheduled transaction."
      assert_selector "#{SCHEDULED} time[datetime='#{NEXT}']"
      assert_display(find(SCHEDULED), "Payment: Visa", "Credit Card Payments: Visa")
      assert_display(find(ROW, text: "Card payment fixture"), "Payment: Visa", "Credit Card Payments: Visa")
      proof("04-checking-after")
      source = ledger.call.where(account: checking).sole
      mirror = ledger.call.where(account: visa).sole
      assert_equal 2, ledger.call.count
      assert_equal [ mirror.id, source.id ], [ source.transfer_transaction_id, mirror.transfer_transaction_id ]
      assert_equal [ visa.id, checking.id ], [ source.transfer_account_id, mirror.transfer_account_id ]
      assert_equal [ "Transfer : Visa", "Transfer : Checking", "Transfer : Visa" ], [ source.payee.name, mirror.payee.name, schedule.payee.name ]
      assert_equal [ [ POSTED, -10_000, "uncleared", nil ], [ POSTED, 10_000, "uncleared", nil ] ], [ source, mirror ].map { |r| r.values_at(:date, :amount, :cleared, :category_id) }
      assert_equal [ schedule.id ], plan.scheduled_transactions.not_deleted.ids
      assert_equal [ FIRST, NEXT, "monthly", -10_000, nil ], schedule.reload.values_at(:date_first, :date_next, :frequency, :amount, :category_id)
      assert_equal [ [ 920_000, -10_000, 910_000 ], [ 0, 10_000, 10_000 ] ], balances.call
      assert_equal 920_000, checking.balance + visa.balance
      assert_equal opening, plan.transactions.not_deleted.where(opening_balance: true).order(:id).map(&:attributes)
      settled_click_button "Undo", exact: true
      assert_text "Undid entering the scheduled transaction."
      assert_empty ledger.call
      assert_equal FIRST, schedule.reload.date_next
      assert_equal [ [ 920_000, 0, 920_000 ], [ 0, 0, 0 ] ], balances.call
      settled_click_button "Redo", exact: true
      assert_text "Redid entering the scheduled transaction."
      assert_equal [ source.id, mirror.id ].sort, ledger.call.ids.sort
      assert_equal NEXT, schedule.reload.date_next
      assert_equal [ [ 920_000, -10_000, 910_000 ], [ 0, 10_000, 10_000 ] ], balances.call
      page.refresh
      assert_selector "#{SCHEDULED} time[datetime='#{NEXT}']"
      assert_display(find(ROW, text: "Card payment fixture"), "Payment: Visa", "Credit Card Payments: Visa")
      proof("05-checking-reloaded")
      visit route.call(visa)
      assert_no_selector SCHEDULED
      assert_display(find(ROW, text: "Card payment fixture"), "Payment: Checking", "")
      assert_selector "#{ROW} time[datetime='#{POSTED}']"
      assert_text "Working $10.00"
      proof("06-visa-after")
      page.refresh
      assert_display(find(ROW, text: "Card payment fixture"), "Payment: Checking", "")
      assert_equal [ source.id, mirror.id ].sort, ledger.call.ids.sort
      proof("07-visa-reloaded")
      assert_register_search("Payment: Checking", [ "Card payment fixture" ])
      visit route.call(checking)
      assert_register_search("Payment: Visa", [ "Card payment fixture" ])
      assert_register_search("Credit Card Payments: Visa", [ "Card payment fixture" ])
      assert_selector "#{SCHEDULED} time[datetime='#{NEXT}']"
      assert_equal [ source.id, mirror.id ].sort, ledger.call.ids.sort
    end
  end

  test "show a manual payment without relabeling ordinary or reverse transfers" do
    travel_to Time.zone.local(2026, 12, 15, 12) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Card payment direction proof")
      checking = Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 1_010_000 })
      visa = Account.open!(budget: plan, attributes: { "name" => "Visa", "type" => "creditCard", "balance" => 0 })
      savings = Account.open!(budget: plan, attributes: { "name" => "Savings", "type" => "savings", "balance" => 0 })
      route = ->(account) { users_budget_account_transactions_path(plan.public_id, account.public_id) }
      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit route.call(checking)
      settled_click_link "Add Transaction"
      fill_in "Payee", with: "To/From Visa"
      fill_in "Memo", with: "Manual card payment"
      find_field("Outflow").send_keys("40")
      settled_click_button "Save", exact: true
      assert_display(find(ROW, text: "Manual card payment"), "Payment: Visa", "Credit Card Payments: Visa")
      source = checking.transactions.not_deleted.where(transfer_account: visa).sole
      mirror = source.transfer_transaction
      assert_equal [ -40_000, 40_000 ], [ source.amount, mirror.amount ]
      assert_equal [ source.id, nil, nil ], [ mirror.transfer_transaction_id, source.category_id, mirror.category_id ]
      assert_equal [ "Transfer : Visa", "Transfer : Checking" ], [ source.payee.name, mirror.payee.name ]
      assert_equal [ 970_000, 40_000 ], [ checking.reload.balance, visa.reload.balance ]
      proof("08-manual-checking")
      visit route.call(visa)
      assert_display(find(ROW, text: "Manual card payment"), "Payment: Checking", "")
      proof("09-manual-visa")

      writer = TransactionWriter.new(plan)
      writer.persist_new!(writer.build("account_id" => checking.public_id, "transfer_account_id" => savings.public_id,
        "date" => POSTED.iso8601, "amount" => -5_000, "memo" => "Ordinary transfer"))
      writer.persist_new!(writer.build("account_id" => visa.public_id, "transfer_account_id" => checking.public_id,
        "date" => POSTED.iso8601, "amount" => -3_000, "memo" => "Reverse transfer"))
      plan.scheduled_transactions.create!(account: checking, payee: savings.transfer_payee, transfer_account: savings,
        date_first: FIRST, date_next: FIRST, frequency: "monthly", amount: -5_000, memo: "Ordinary schedule")
      plan.scheduled_transactions.create!(account: visa, payee: checking.transfer_payee, transfer_account: checking,
        date_first: FIRST, date_next: FIRST, frequency: "monthly", amount: -3_000, memo: "Reverse schedule")
      before = [ plan.transactions.order(:id).map(&:attributes), plan.scheduled_transactions.order(:id).map(&:attributes) ]
      visit route.call(checking)
      assert_display(find(ROW, text: "Ordinary transfer"), "Transfer : Savings", "")
      assert_display(find(SCHEDULED, text: "Ordinary schedule"), "Transfer : Savings", "")
      assert_display(find(ROW, text: "Reverse transfer"), "Transfer : Visa", "")
      assert_display(find(ROW, text: "Manual card payment"), "Payment: Visa", "Credit Card Payments: Visa")
      proof("10-checking-controls")
      assert_register_search("Payment: Visa", [ "Manual card payment" ], proof_name: "12-search-checking-payee")
      assert_register_search("Credit Card Payments: Visa", [ "Manual card payment" ], proof_name: "13-search-checking-category")
      assert_register_search("Transfer : Visa", [ "Manual card payment", "Reverse transfer" ], proof_name: "14-search-checking-stored")
      assert_register_search("Transfer : Savings", [ "Ordinary transfer" ])
      assert_selector SCHEDULED, text: "Ordinary schedule"
      visit route.call(visa)
      assert_display(find(ROW, text: "Reverse transfer"), "Transfer : Checking", "")
      assert_display(find(SCHEDULED, text: "Reverse schedule"), "Transfer : Checking", "")
      assert_display(find(ROW, text: "Manual card payment"), "Payment: Checking", "")
      proof("11-visa-controls")
      assert_register_search("Payment: Checking", [ "Manual card payment" ], proof_name: "15-search-visa-payee")
      assert_register_search("Credit Card Payments: Visa", [], proof_name: "16-search-visa-no-category")
      assert_register_search("Transfer : Checking", [ "Manual card payment", "Reverse transfer" ])
      assert_selector SCHEDULED, text: "Reverse schedule"
      visit route.call(savings)
      assert_display(find(ROW, text: "Ordinary transfer"), "Transfer : Checking", "")
      assert_equal before, [ plan.transactions.order(:id).map(&:attributes), plan.scheduled_transactions.order(:id).map(&:attributes) ]
    end
  end

  private
    def assert_register_search(query, expected_memos, proof_name: nil)
      fill_in "Search transactions", with: query
      settled_click_button_until "Search", exact: true
      assert_current_path(/(?:\?|&)q=#{Regexp.escape(URI.encode_www_form_component(query))}(?:&|$)/)
      assert_selector ROW, count: expected_memos.length
      assert_equal expected_memos.sort, all("#{ROW} td[data-label=Memo]").map(&:text).sort
      proof(proof_name) if proof_name
    end

    def assert_display(row, payee, category)
      within(row) do
        assert_selector "td[data-label=Payee]", exact_text: payee
        assert_selector "td[data-label=Category]", exact_text: category
      end
    end

    def proof(name)
      return unless ENV["CARD_PAYMENT_REGISTER_PROOF"]

      save_screenshot(File.join(ENV.fetch("CARD_PAYMENT_REGISTER_PROOF"), "#{name}.png"))
    end
end
