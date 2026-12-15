require "application_system_test_case"

# #62 register search in a real browser, normal user interaction only: type, read
# the field back, then submit with Enter or with the Search button, and assert the
# navigation and the listed rows. [engineering] The reference only showed that
# typing alone does not filter; submit behavior is asserted here for this app.
#
# Every date in the scenario is fixed with travel_to so the date-sensitive
# assertions are deterministic: the account's Starting Balance row and the
# recurrence rows are all seeded under the same fixed clock, and the "This month"
# flow runs once at a normal mid-month date and once on the first of a month, the
# boundary where seeding Recurrence B at Date.current - 1 put it in the prior
# month and the "This month" chip hid it. Test timezone: the app leaves
# config.time_zone unset, so Time.zone is UTC and the fixed clocks below are UTC
# noon; Date.current is the UTC date in both the test and the in-process server
# threads (the real clock near a UTC midnight is exactly the boundary case).
class RegisterSearchSystemTest < ApplicationSystemTestCase
  MID_MONTH = Time.utc(2026, 11, 23, 12, 0, 0)
  DAY_ONE = Time.utc(2026, 12, 1, 12, 0, 0)

  setup do
    @user = users(:one)
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  # Both recurrences always land inside the current month so the "This month" chip
  # never hides them, on any calendar date. Corner Shop stays in the prior month,
  # so "This month" still filters something out. The whole scenario is seeded here,
  # under the test's fixed clock, so the account's Starting Balance row (dated
  # Date.current by Account.open!) always falls inside "This month".
  # The register orders by `date desc, created_at desc`. travel_to freezes the
  # clock, so without the explicit stamps below every row would share one
  # created_at and a date tie (Recurrence A and B on the 1st of a month) would
  # fall back to unspecified database order. Stamping distinct creation
  # timestamps makes the [A, B] order deterministic on every date.
  def seed_register_scenario
    @plan = PlanLifecycle.create_plan(@user, name: "Search plan")
    @account = Account.open!(budget: @plan, attributes: { "name" => "Savings", "type" => "savings", "balance" => 45_000 })
    writer = TransactionWriter.new(@plan)
    [ [ "Recurrence B", Date.current.beginning_of_month, 2.seconds ], [ "Recurrence A", Date.current, 1.second ], [ "Corner Shop", Date.current.beginning_of_month - 3, 3.seconds ] ].each_with_index do |(payee, date, age), index|
      record = writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => date.iso8601,
        "amount" => -(index + 1) * 1000, "payee_name" => payee, "cleared" => "uncleared"))
      record.update_column(:created_at, Time.current - age)
    end
    visit users_budget_account_transactions_path(@plan.public_id, @account.public_id)
  end

  def payees = all("tbody tr td[data-label=Payee]").map(&:text)

  test "typing alone does not filter, then Enter submits the search" do
    travel_to MID_MONTH do
      seed_register_scenario
      field = find_field("Search transactions")
      field.send_keys("Recurrence")
      assert_equal "Recurrence", field.value
      assert_equal 4, all("tbody tr").size
      assert_no_current_path(/q=/)
      field.send_keys(:enter)
      assert_current_path(/q=Recurrence/)
      assert_selector ".register-page__hidden", text: "2 transactions hidden by filters"
      assert_equal [ "Recurrence A", "Recurrence B" ], payees
      assert_equal "Recurrence", find_field("Search transactions").value
    end
  end

  test "the Search button submits, a date chip keeps the search, and Clear search restores the rows" do
    travel_to MID_MONTH do
      seed_register_scenario
      search_chip_and_clear_flow
    end
  end

  test "the Search button and the This month chip work on the first of a month" do
    travel_to DAY_ONE do
      seed_register_scenario
      search_chip_and_clear_flow
    end
  end

  # The "This month" assertion is the intended one: the Starting Balance row and
  # both recurrences are inside the current month and must stay listed, on any
  # date the suite runs.
  def search_chip_and_clear_flow
    field = find_field("Search transactions")
    field.send_keys("Recurrence")
    assert_equal "Recurrence", field.value
    settled_click_button_until "Search"
    assert_current_path(/q=Recurrence/)
    assert_equal [ "Recurrence A", "Recurrence B" ], payees
    click_link "This month"
    assert_current_path(/period=this_month/)
    assert_current_path(/q=Recurrence/)
    assert_selector "nav[aria-label=Dates] a[aria-current=true]", text: "This month"
    assert_equal [ "Recurrence A", "Recurrence B" ], payees
    click_link "Clear search"
    assert_no_current_path(/q=/)
    assert_selector "nav[aria-label=Dates] a[aria-current=true]", text: "This month"
    assert_equal 3, all("tbody tr").size
  end

  test "memo and category searches match the captured posted rows after Enter" do
    travel_to MID_MONTH do
      seed_memo_category_fixture
      initial_state = search_snapshot
      field = find_field("Search transactions")
      field.send_keys("memo 3")
      assert_equal 6, all("tbody tr").size
      assert_no_current_path(/q=/)
      field.send_keys(:enter)
      assert_selector 'td[data-label="Memo"]', count: 1
      assert_selector 'td[data-label="Memo"]', exact_text: "memo 3"
      assert_equal [ "memo 3" ], displayed_memos
      assert_selector 'td[data-label="Running Balance"] .money', exact_text: "$940.00"
      assert_equal initial_state, search_snapshot
      click_link "Clear search"
      assert_selector 'td[data-label="Memo"]', count: 6

      commit_search "Dining"
      assert_selector 'td[data-label="Category"]', exact_text: "Dining out", count: 3
      assert_equal [ "memo 6", "memo 4", "memo 2" ], displayed_memos
      assert_equal initial_state, search_snapshot
    end
  end

  test "literal memo input, date presets, scheduled and reconciled visibility remain separate" do
    travel_to MID_MONTH do
      seed_memo_category_fixture
      cafe = @plan.payees.find_by!(name: "Cafe")
      @account.transactions.find_by!(memo: "memo 5").update!(memo: "coupon 50xxoff")
      @plan.scheduled_transactions.create!(account: @account, payee: cafe, amount: -15_000, memo: "Not a matching memo", frequency: "never",
        date_first: Date.current + 1, date_next: Date.current + 1)
      initial_state = search_snapshot
      commit_search "50%_OFF"
      assert_selector 'td[data-label="Memo"]', count: 2
      assert_selector 'td[data-label="Memo"]', exact_text: "coupon 50%_off"
      assert_equal [ "Not a matching memo", "coupon 50%_off" ], displayed_memos
      commit_search "Dining"
      assert_selector 'td[data-label="Category"]', exact_text: "Dining out", count: 3
      click_link "Last month", exact: true
      assert_current_path(/period=last_month/)
      assert_equal [ "Not a matching memo" ], displayed_memos
      click_link "This month", exact: true
      assert_selector 'td[data-label="Category"]', exact_text: "Dining out", count: 3
      assert_equal initial_state, search_snapshot
      assert_selector ".register-page__hidden", text: "1 reconciled transaction hidden"
    end
  end

  private
    def seed_memo_category_fixture
      @plan = PlanLifecycle.create_plan(@user, name: "Search by fields plan")
      @account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 1_000_000 })
      @account.transactions.find_by!(opening_balance: true).update!(cleared: "reconciled")
      groceries = @plan.categories.find_by!(name: "Groceries")
      dining = @plan.categories.find_by!(name: "Dining out")
      writer = TransactionWriter.new(@plan)
      %w[Grocer Grocer Cafe Cafe Grocer Cafe].each_with_index do |payee, index|
        memo = index.zero? ? "coupon 50%_off" : "memo #{index + 1}"
        writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601,
          "payee_name" => payee, "category_id" => (index.even? ? groceries : dining).public_id,
          "memo" => memo, "amount" => -(index + 1) * 10_000, "cleared" => "uncleared", "approved" => true))
              .update_column(:created_at, Time.current - (10 - index).minutes)
      end
      @account.transactions.find_by!(opening_balance: true).update_column(:created_at, Time.current - 11.minutes)
      visit users_budget_account_transactions_path(@plan.public_id, @account.public_id, running_balance: "1")
    end

    def search_snapshot = [ @account.transactions.count, @account.reload.balance, @plan.reload.knowledge ]
    def displayed_memos = all('td[data-label="Memo"]').map(&:text)

    def commit_search(query)
      fill_in "Search transactions", with: query
      find_field("Search transactions").send_keys(:enter)
      assert_current_path(/q=/)
    end
end
