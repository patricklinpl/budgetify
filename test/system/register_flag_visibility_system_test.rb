require "application_system_test_case"

class RegisterFlagVisibilitySystemTest < ApplicationSystemTestCase
  setup do
    user = users(:one)
    @plan = PlanLifecycle.create_plan(user, name: "Flag visibility plan")
    @account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    writer = TransactionWriter.new(@plan)
    @posted = writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601,
      "payee_name" => "Cafe", "memo" => "Posted purchase", "amount" => -12_000, "cleared" => "uncleared", "approved" => true))
    @posted.update!(flag_color: "red")
    @scheduled = @plan.scheduled_transactions.create!(account: @account, payee: @plan.payees.create!(name: "Future bill"),
      amount: -2_500, flag_color: "blue", frequency: "never", date_first: Date.current + 7, date_next: Date.current + 7)
    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  test "hide and show removes the entire column, persists on reload, and never writes" do
    state = snapshot
    visit register_path
    assert_flags_shown
    click_link "Hide Flags", exact: true
    assert_current_path(/flags=0/)
    assert_flags_hidden
    visit page.current_url
    assert_flags_hidden
    assert_selector 'td[data-label="Payee"]', exact_text: "Cafe"
    assert_selector 'td[data-label="Payee"]', exact_text: "Future bill"
    assert_equal state, snapshot
    assert_equal [ 10, 10, 10 ], cell_counts

    click_link "Show Flags", exact: true
    assert_no_current_path(/flags=/)
    assert_flags_shown
    assert_equal [ 11, 11, 11 ], cell_counts
    assert_equal state, snapshot
  end

  test "date, search, running balance and reconcile visibility retain the flag choice" do
    visit register_path
    click_link "Show Running Balance", exact: true
    # This sequence checks settled filter links, not two overlapping visits.
    assert_current_path(/running_balance=1/)
    assert_selector 'td[data-label="Running Balance"] .money', exact_text: "$88.00"
    click_link "Hide Flags", exact: true
    assert_flags_hidden
    assert_selector 'td[data-label="Running Balance"] .money', exact_text: "$88.00"
    click_link "Show Reconciled", exact: true
    assert_current_path(/reconciled=1/)
    click_link "This month", exact: true
    assert_current_path(/period=this_month/)
    fill_in "Search transactions", with: "Red"
    click_button "Search", exact: true
    assert_current_path(/q=Red/)
    assert_flags_hidden
    assert_selector 'td[data-label="Payee"]', exact_text: "Cafe"
    assert_selector 'td[data-label="Payee"]', exact_text: "Future bill"
    assert_selector 'td[data-label="Running Balance"] .money', exact_text: "$88.00"
    assert_selector 'td[data-label="Running Balance"] .money', count: 1

    find('input[data-selection-target="row"][aria-label$=" Cafe"]').click
    within(".register-selection-bar") { assert_button "Flag", exact: true }
    click_link "Clear search"
    assert_flags_hidden
    assert_no_current_path(/q=/)
  end

  test "overlapping register display toggles keep both requested columns [engineering]" do
    before = snapshot
    visit users_budget_account_transactions_path(@plan.public_id, @account.public_id, reconciled: "1", period: "this_month", q: "Cafe")
    pause_next_display_visit("running_balance", "1")
    click_link "Show Running Balance", exact: true
    assert_selector "html[data-display-visit-paused]", visible: :all
    assert_current_path(/reconciled=1/)
    assert_link "Hide Flags", exact: true
    save_screenshot("register-display-first-pending.png")
    click_link "Hide Flags", exact: true
    assert_flags_hidden
    save_screenshot("register-display-after-overlap.png")
    assert_selector 'td[data-label="Running Balance"] .money', exact_text: "$88.00"
    assert_equal({ "flags" => "0", "period" => "this_month", "q" => "Cafe", "reconciled" => "1", "running_balance" => "1" }, display_params)
    page.refresh
    assert_flags_hidden
    assert_selector 'td[data-label="Running Balance"] .money', exact_text: "$88.00"

    pause_next_display_visit("flags", nil)
    click_link "Show Flags", exact: true
    assert_selector "html[data-display-visit-paused]", visible: :all
    assert_link "Hide Running Balance", exact: true
    find_link("Hide Running Balance", exact: true).send_keys(:enter)
    assert_selector 'td[data-label="Flag"]', count: 2
    assert_no_selector 'td[data-label="Running Balance"]'
    assert_equal({ "period" => "this_month", "q" => "Cafe", "reconciled" => "1" }, display_params)
    save_screenshot("register-display-both-restored.png")
    assert_equal before, snapshot
  end

  private
    # Hold just the first matching GET until the next GET, without stubbing a
    # response or action. This leaves the original toolbar in place for the
    # second native activation. Both visits still use Turbo and the Rails app.
    def pause_next_display_visit(param, value)
      page.execute_script(<<~JS, param, value)
        const [name, value] = arguments;
        const root = document.documentElement;
        delete root.dataset.displayVisitPaused;
        let resume;
        function pause(event) {
          if (resume) {
            document.removeEventListener("turbo:before-fetch-request", pause);
            resume();
          } else if (event.target === root && event.detail.url.searchParams.get(name) === value) {
            event.preventDefault();
            resume = event.detail.resume;
            root.dataset.displayVisitPaused = "true";
          }
        }
        document.addEventListener("turbo:before-fetch-request", pause);
      JS
    end

    def display_params
      Rack::Utils.parse_query(URI.parse(page.current_url).query)
    end

    def register_path = users_budget_account_transactions_path(@plan.public_id, @account.public_id)

    def snapshot
      [ @plan.transactions.count, @plan.scheduled_transactions.count, @account.reload.balance,
        @posted.reload.flag_color, @scheduled.reload.flag_color, @plan.reload.knowledge ]
    end

    def assert_flags_shown
      assert_selector 'td[data-label="Flag"]', count: 3
      assert_selector "thead th", text: "Flag", visible: :all
    end

    def assert_flags_hidden
      assert_no_selector 'td[data-label="Flag"]', visible: :all
      assert_no_selector "thead th", text: "Flag", visible: :all
      assert_link "Show Flags", exact: true
    end

    def cell_counts = all("tbody tr").map { |row| row.all("td").size }
end
