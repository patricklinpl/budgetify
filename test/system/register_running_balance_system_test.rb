require "application_system_test_case"

class RegisterRunningBalanceSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Running balance plan")
    @checking = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 1_000_000 })
    @checking.transactions.find_by!(opening_balance: true).update!(cleared: "reconciled")
    groceries = @plan.categories.find_by!(name: "Groceries")
    dining = @plan.categories.find_by!(name: "Dining out")
    writer = TransactionWriter.new(@plan)
    %w[Grocer Grocer Cafe Cafe Grocer Cafe].each_with_index do |name, i|
      writer.persist_new!(writer.build("account_id" => @checking.public_id, "date" => Date.current.iso8601,
        "payee_name" => name, "category_id" => (i.even? ? groceries : dining).public_id,
        "memo" => "memo#{i + 1}", "amount" => -(i + 1) * 10_000, "cleared" => "uncleared", "approved" => true))
    end
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  test "opt-in running balance matches the posted checking fixture and never writes" do
    baseline = snapshot
    visit register_path
    assert_no_selector 'td[data-label="Running Balance"]'
    click_link "This month", exact: true
    assert_selector 'nav[aria-label="Dates"] a[aria-current=true]', exact_text: "This month"
    click_link "Show Reconciled", exact: true
    assert_link "Hide Reconciled", exact: true
    click_link "Show Running Balance", exact: true
    assert_selector 'td[data-label="Running Balance"] .money', count: 7
    assert_equal %w[$790.00 $850.00 $900.00 $940.00 $970.00 $990.00 $1,000.00], displayed_balances
    assert_equal %w[memo6 memo5 memo4 memo3 memo2 memo1], all('td[data-label="Memo"]').map(&:text).reject(&:blank?)
    assert_equal baseline, snapshot
    click_link "Hide Running Balance"
    assert_no_selector 'td[data-label="Running Balance"]'
    assert_equal baseline, snapshot
  end

  test "hidden posted rows still contribute, scheduled rows have no projected balance" do
    payee = @plan.payees.create!(name: "Future bill")
    @plan.scheduled_transactions.create!(account: @checking, payee: payee, amount: -17_500, frequency: "never",
      date_first: Date.current + 7, date_next: Date.current + 7)
    visit register_path
    click_link "Show Running Balance"
    assert_selector 'td[data-label="Running Balance"] .money', count: 6
    assert_equal %w[$790.00 $850.00 $900.00 $940.00 $970.00 $990.00], displayed_balances
    within(".data-table__row--scheduled") do
      assert_no_selector 'td[data-label="Running Balance"] .money'
    end
    assert_text "Running balances are shown for posted transactions only."
    fill_in "Search transactions", with: "Cafe"
    click_button "Search"
    assert_selector 'td[data-label="Running Balance"] .money', count: 3
    assert_equal %w[$790.00 $900.00 $940.00], displayed_balances
    click_link "Last month", exact: true
    assert_no_selector 'td[data-label="Running Balance"] .money'
    assert_link "Hide Running Balance"
  end

  test "Hide Amounts masks running balances before and after reload" do
    visit register_path
    click_link "Show Running Balance"
    assert_equal "$790.00", displayed_balances.first
    find("#plan-menu-trigger").click
    within("#plan-menu") { click_button "Hide Amounts" }
    within("#hide-amounts-dialog[open]") { click_button "Continue" }
    assert_selector 'td[data-label="Running Balance"] .money', exact_text: DataTableHelper::HIDDEN_AMOUNT, count: 6
    visit page.current_url
    assert_selector 'td[data-label="Running Balance"] .money', exact_text: DataTableHelper::HIDDEN_AMOUNT, count: 6
    find("#plan-menu-trigger").click
    within("#plan-menu") { click_button "Unhide Amounts" }
    assert_selector 'td[data-label="Running Balance"] .money', exact_text: "$790.00"
  ensure
    page.execute_script("window.localStorage.removeItem('budgetify.hideAmounts')")
  end

  test "a working balance without matching posted history shows no invented number" do
    @checking.update!(balance: 791_000)
    visit register_path(running_balance: "1")
    assert_text "Running balances are unavailable because the posted history doesn't match the working balance."
    assert_no_selector 'td[data-label="Running Balance"] .money'
  end

  test "a split counts once and the underlying milliunits survive currency rounding" do
    category = @plan.category_groups.first.categories.first
    writer = TransactionWriter.new(@plan)
    writer.persist_new!(writer.build("account_id" => @checking.public_id, "date" => Date.current.iso8601,
      "payee_name" => "Split Shop", "amount" => -1_234, "cleared" => "uncleared", "subtransactions" => [
        { "category_id" => category.public_id, "amount" => -234 }, { "category_id" => category.public_id, "amount" => -1_000 }
      ]))
    visit register_path(running_balance: "1")
    row = find("tr", text: "Split Shop")
    within(row) { assert_selector 'td[data-label="Running Balance"] .money', exact_text: "$788.77 (exact 788.766)" }
    assert_equal 788_766, @checking.reload.balance
  end

  test "a savings account does not offer the bounded checking-register toggle" do
    savings = @plan.accounts.create!(name: "Savings", type: "savings")
    visit users_budget_account_transactions_path(@plan.public_id, savings.public_id, running_balance: "1")
    assert_no_link "Show Running Balance"
    assert_no_link "Hide Running Balance"
    assert_no_selector 'td[data-label="Running Balance"]'
  end

  test "overlapping date, reconciled and Running Balance links keep all choices" do
    before = snapshot
    visit register_path
    hold_register_visits(2)
    click_link "This month", exact: true
    wait_for_held_visit(1)
    click_link "Show Reconciled", exact: true
    wait_for_held_visit(2)
    click_link "Show Running Balance", exact: true
    assert_link "Hide Running Balance", exact: true
    capture_overlap("show")
    assert_equal({ "period" => "this_month", "reconciled" => "1", "running_balance" => "1" }, register_options)
    assert_selector 'nav[aria-label="Dates"] a[aria-current=true]', exact_text: "This month"
    assert_link "Hide Reconciled", exact: true
    assert_selector 'td[data-label="Running Balance"] .money', count: 7
    assert_equal "$1,000.00", displayed_balances.last
    page.refresh
    assert_selector 'td[data-label="Running Balance"] .money', count: 7
    assert_equal before, snapshot
  end

  test "overlapping resets clear date and reconciled without losing other register options" do
    before = snapshot
    visit register_path(period: "this_month", reconciled: "1", flags: "0", q: "memo")
    hold_register_visits(2)
    click_link "All dates", exact: true
    wait_for_held_visit(1)
    click_link "Hide Reconciled", exact: true
    wait_for_held_visit(2)
    click_link "Show Running Balance", exact: true
    assert_link "Hide Running Balance", exact: true
    capture_overlap("reset")
    assert_equal({ "flags" => "0", "q" => "memo", "running_balance" => "1" }, register_options)
    assert_selector 'nav[aria-label="Dates"] a[aria-current=true]', exact_text: "All dates"
    assert_link "Show Reconciled", exact: true
    assert_link "Show Flags", exact: true
    assert_selector 'td[data-label="Running Balance"] .money', count: 6
    assert_equal before, snapshot
  end

  test "a modified click still follows its native URL in another tab" do
    visit register_path
    hold_register_visits(1)
    click_link "This month", exact: true
    wait_for_held_visit(1)
    opened = window_opened_by do
      find_link("Show Reconciled", exact: true).click(:control)
    end
    within_window(opened) do
      assert_link "Hide Reconciled", exact: true
      assert_equal({ "reconciled" => "1" }, register_options)
      assert_selector 'nav[aria-label="Dates"] a[aria-current=true]', exact_text: "All dates"
    end
    assert_empty register_options
    assert_link "Show Reconciled", exact: true
  ensure
    opened&.close
  end

  private
    # Like #533's controlled overlap: hold Turbo before fetching the first
    # visits, without replacing any server response or simulating the clicks.
    def hold_register_visits(count)
      page.execute_script(<<~JS, count)
        const limit = arguments[0];
        const root = document.documentElement;
        delete root.dataset.registerVisitsHeld;
        const held = [];
        function pause(event) {
          if (event.target !== root || !event.detail.url.pathname.endsWith("/transactions")) return;
          if (held.length < limit) {
            event.preventDefault();
            held.push(event.detail.resume);
            root.dataset.registerVisitsHeld = held.length;
          } else {
            document.removeEventListener("turbo:before-fetch-request", pause);
            held.forEach((resume) => resume());
          }
        }
        document.addEventListener("turbo:before-fetch-request", pause);
      JS
    end

    def wait_for_held_visit(count)
      assert_selector "html[data-register-visits-held='#{count}']", visible: :all
    end

    def register_options = Rack::Utils.parse_query(URI.parse(page.current_url).query)

    def capture_overlap(name)
      return unless ENV["REGISTER_OVERLAP_PROOF"]

      save_screenshot(File.join(ENV.fetch("REGISTER_OVERLAP_PROOF"), "#{name}.png"))
    end

    def register_path(**params) = users_budget_account_transactions_path(@plan.public_id, @checking.public_id, **params)

    def displayed_balances = all('td[data-label="Running Balance"] .money').map(&:text)

    def snapshot = [ @checking.transactions.count, @checking.reload.balance, @plan.reload.knowledge ]
    end
