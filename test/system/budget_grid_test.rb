require "application_system_test_case"

# Real browser run of the budget grid: the shared field controller validates
# and keeps rejected text, a clean commit saves, and the phone layout keeps
# every amount on screen with 44px controls.
class BudgetGridSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Grid plan")
    group = @plan.category_groups.create!(name: "Everyday")
    @category = group.categories.create!(budget: @plan, name: "Zebra fund")
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit users_budget_path(@plan.public_id)
  end

  teardown { page.driver.browser.manage.window.resize_to(1400, 1400) }

  # Stimulus connects after load; typing before that would skip the controller.
  def grid_field
    assert_selector "[data-controller~=field][data-field-ready=true]", minimum: 1, visible: :all
    find("[data-testid='assigned-editor-#{@category.public_id}']").click
    find_field("Assigned for Zebra fund")
  end

  GRID_FIELD_STATE_JS = <<~JS
    (() => {
      const label = [...document.querySelectorAll("label")].find((l) => l.textContent.trim() === "Assigned for Zebra fund");
      const el = label ? document.getElementById(label.htmlFor) : [...document.querySelectorAll("input")].find((i) => (i.getAttribute("aria-label") || "").includes("Zebra fund"));
      const host = el && el.closest("[data-controller~=field]");
      const active = document.activeElement;
      return JSON.stringify({
        field: el ? { value: el.value, connected: el.isConnected, focused: el === active, ready: host ? host.getAttribute("data-field-ready") : "no host", invalid: el.getAttribute("aria-invalid") } : "not found",
        active: active ? active.tagName + "#" + active.id : "none"
      });
    })()
  JS

  def grid_state
    page.evaluate_script(GRID_FIELD_STATE_JS)
  rescue => e
    "unavailable: #{e.class}"
  end

  # Observation only. Native Capybara set and Enter, with the input log
  # installed first and a before, after-set and after-Enter record of the
  # document identity, field value and focus. Appended to a failing
  # expectation by with_grid_diagnostics. Nothing is retried or replaced.
  def grid_enter(field, text)
    install_input_log
    @grid_trace = [ { step: "before", doc: doc_state, state: grid_state } ]
    field.set(text)
    @grid_trace << { step: "after set", doc: doc_state, state: grid_state }
    field.send_keys(:enter)
    @grid_trace << { step: "after Enter", doc: doc_state, state: grid_state }
  end

  def with_grid_diagnostics
    yield
  rescue Minitest::Assertion, Capybara::ExpectationNotFound => e
    log = (page.evaluate_script("window.__inputLog") rescue "unavailable")
    raise e.class, "#{e.message}\nGrid trace: #{(@grid_trace || []).to_json}\nNow: #{grid_state}\nDocument now: #{doc_state}\nInput log (last 60): #{Array(log).last(60).to_json}"
  end

  # With an error showing, a long message wraps and never pushes Available or
  # any amount out of the table at desktop, tablet and phone widths.
  def assert_grid_fits_with_error(text)
    [ [ 1400, 1000 ], [ 1280, 900 ], [ 1024, 800 ], [ 390, 844 ] ].each do |width, height|
      page.driver.browser.manage.window.resize_to(width, height)
      assert_selector ".field__error", text: text
      fits = page.evaluate_script(<<~JS)
        (() => {
          const wrap = document.querySelector(".budget-grid .data-table").parentElement;
          const box = wrap.getBoundingClientRect();
          const cells = [...document.querySelectorAll(".budget-grid tbody tr:not([hidden]) td:last-child")].filter((c) => c.getClientRects().length);
          return {
            wrapFits: wrap.scrollWidth <= wrap.clientWidth + 1,
            pageFits: document.documentElement.scrollWidth <= innerWidth + 1,
            available: cells.length > 0 && cells.every((c) => { const r = c.getBoundingClientRect(); return r.right <= box.right + 1 && r.left >= box.left - 1 })
          };
        })()
      JS
      assert_equal({ "wrapFits" => true, "pageFits" => true, "available" => true }, fits, "error state overflows at #{width}px")
    end
  end

  def assigned
    @category.reload.month_category_for(Date.current.beginning_of_month).budgeted.to_i
  end

  test "Assigned shows a formatted amount until opened and ignores an unchanged blur" do
    amount = find_button("Edit assigned for Zebra fund: $0.00", exact: true)
    assert_no_field "Assigned for Zebra fund"
    assert_no_button "Set assigned for Zebra fund"
    amount.send_keys(:enter)
    field = find_field("Assigned for Zebra fund")
    assert_equal [ true, 0, 4 ], page.evaluate_script(<<~JS, field)
      [document.activeElement === arguments[0], arguments[0].selectionStart, arguments[0].selectionEnd]
    JS
    field.send_keys(:tab)
    assert_no_field "Assigned for Zebra fund"
    assert_equal 0, @plan.money_movements.count

    grid_field.set("43.21")
    find_field("Assigned for Zebra fund").send_keys(:tab)
    assert_text "Zebra fund assigned $43.21"
    assert_button "Edit assigned for Zebra fund: $43.21", exact: true
    assert_equal 43_210, assigned
    assert_equal 1, @plan.money_movements.count
  end

  # #56 CAT-EXPR-01 [reference T]: the expression commits as 20 in a real
  # browser; invalid text below keeps its inline error and saves nothing,
  # the deliberate [engineering] deviation from the reference's save-0.
  test "Enter commits an expression and saves it" do
    field = grid_field
    grid_enter(field, "10+5*2")
    with_grid_diagnostics { assert_text "Zebra fund assigned $20.00." }
    assert_equal 20_000, assigned

    # Aborted request: outcome unknown, text kept, visible failure, Enter retries once, then it works.
    visit users_budget_path(@plan.public_id)
    field = grid_field
    page.execute_script("window.__real = window.fetch; window.__calls = 0; window.fetch = function() { window.__calls++; return Promise.reject(new TypeError('Failed to fetch')) }")
    field.set("30")
    field.send_keys(:enter)
    assert_text "Could not confirm the save"
    assert_field "Assigned for Zebra fund", with: "30"
    assert_equal 1, page.evaluate_script("window.__calls")
    assert_grid_fits_with_error("Could not confirm the save")
    page.execute_script("window.fetch = window.__real")
    find_field("Assigned for Zebra fund").send_keys(:enter)
    assert_text "Zebra fund assigned $30.00"
    assert_equal 30_000, assigned

    # Yen plan: no dollar "Saved" announcement before the server answers; one request.
    @plan.update!(currency_format: @plan.currency_format.as_json.merge("decimal_digits" => 0, "currency_symbol" => "\u00a5", "symbol_first" => true))
    visit users_budget_path(@plan.public_id)
    field = grid_field
    field.set("1200")
    # Hold the request to look at the page before the server answers.
    page.execute_script("window.__subs = 0; document.querySelectorAll('form[data-controller~=submit]').forEach(f => f.addEventListener('submit', e => { window.__subs++; e.preventDefault() }))")
    field.send_keys(:enter, :enter, :tab)
    assert_equal 1, page.evaluate_script("window.__subs")
    assert_field "Assigned for Zebra fund", with: "1200"
    assert_equal "Saving", field.find(:xpath, "ancestor::div[@data-controller='field']").find("[data-field-target=status]", visible: :all).text(:all)
    visit users_budget_path(@plan.public_id)
    field = grid_field
    field.set("1200")
    field.send_keys(:enter)
    assert_text "Zebra fund assigned \u00a51,200"
    assert_equal 1_200_000, assigned
  end

  test "Escape after an unconfirmed save reopens the amount actually stored" do
    field = grid_field
    page.execute_script(<<~JS)
      window.__real = window.fetch;
      window.fetch = function(request, options) {
        if (options?.method?.toUpperCase() === "POST") return Promise.reject(new TypeError("No response"));
        return window.__real(request, options);
      };
    JS
    grid_enter(field, "30")
    assert_text "Press Enter to retry or Escape to check the saved amount"
    assert_field "Assigned for Zebra fund", with: "30"
    field.send_keys(:escape)
    assert_button "Edit assigned for Zebra fund: $0.00", exact: true
    assert_no_field "Assigned for Zebra fund"
    assert_selector "[data-testid='assigned-editor-#{@category.public_id}']:focus"
    grid_field
    assert_field "Assigned for Zebra fund", with: "0.00"
    assert_equal 0, assigned
    assert_equal 0, @plan.money_movements.count
  end

  test "Escape reconciles if the write completed but its response was lost" do
    field = grid_field
    page.execute_script(<<~JS)
      window.__real = window.fetch;
      window.fetch = async function(request, options) {
        const response = await window.__real(request, options);
        if (options?.method?.toUpperCase() === "POST") throw new TypeError("Reply lost after write");
        return response;
      };
    JS
    grid_enter(field, "30")
    assert_text "Press Enter to retry or Escape to check the saved amount"
    assert_field "Assigned for Zebra fund", with: "30"
    assert_equal 30_000, assigned
    field.send_keys(:escape)
    assert_button "Edit assigned for Zebra fund: $30.00", exact: true
    assert_no_field "Assigned for Zebra fund"
    assert_selector "[data-testid='assigned-editor-#{@category.public_id}']:focus"
    grid_field
    assert_field "Assigned for Zebra fund", with: "30.00"
    assert_equal 1, @plan.money_movements.count
  end

  test "Escape does not move focus back if the user leaves during the read" do
    field = grid_field
    page.execute_script(<<~JS)
      window.__real = window.fetch;
      window.fetch = function(request, options) {
        if (options?.method?.toUpperCase() === "POST") return Promise.reject(new TypeError("No response"));
        return new Promise((resolve, reject) => { window.__releaseRead = () => window.__real(request, options).then(resolve, reject); });
      };
    JS
    grid_enter(field, "30")
    assert_text "Press Enter to retry or Escape to check the saved amount"
    field.send_keys(:escape)
    assert_text "Checking the saved amount"
    field.send_keys(:tab)
    assert_equal false, page.evaluate_script("document.activeElement === arguments[0]", field)
    page.execute_script("window.__releaseRead()")
    assert_button "Edit assigned for Zebra fund: $0.00", exact: true
    assert_no_selector "[data-testid='assigned-editor-#{@category.public_id}']:focus"
  end

  test "an unavailable reconciliation keeps the attempted value and Escape can check again" do
    field = grid_field
    page.execute_script("window.__real = window.fetch; window.fetch = () => Promise.reject(new TypeError('Offline'));")
    grid_enter(field, "30")
    assert_text "Press Enter to retry or Escape to check the saved amount"
    field.send_keys(:escape)
    assert_text "Could not check the saved amount. Your text is kept."
    assert_field "Assigned for Zebra fund", with: "30"
    assert_no_button "Edit assigned for Zebra fund: $0.00", exact: true
    page.execute_script("window.fetch = window.__real")
    field.send_keys(:escape)
    assert_button "Edit assigned for Zebra fund: $0.00", exact: true
    grid_field
    assert_field "Assigned for Zebra fund", with: "0.00"
  end

  test "a confirmed server rejection cancels against the server baseline" do
    field = grid_field
    page.execute_script(<<~JS)
      window.__real = window.fetch;
      window.fetch = function(request, options) {
        if (options?.method?.toUpperCase() === "POST") options.body.set("assigned[amount]", "10+");
        return window.__real(request, options);
      };
    JS
    grid_enter(field, "30")
    assert_text "Nothing was changed"
    assert_field "Assigned for Zebra fund", with: "10+"
    page.execute_script("window.fetch = () => { throw new Error('confirmed rejection must not recheck'); };")
    find_field("Assigned for Zebra fund").send_keys(:escape)
    assert_button "Edit assigned for Zebra fund: $0.00", exact: true
    grid_field
    assert_field "Assigned for Zebra fund", with: "0.00"
    assert_equal 0, @plan.money_movements.count
  end

  test "an unmarked HTTP failure is uncertain even when it has a response" do
    field = grid_field
    page.execute_script(<<~JS)
      window.__real = window.fetch;
      window.fetch = function(request, options) {
        if (options?.method?.toUpperCase() === "POST") return Promise.resolve(new Response("Gateway error", {status: 502}));
        return window.__real(request, options);
      };
    JS
    grid_enter(field, "30")
    assert_text "Press Enter to retry or Escape to check the saved amount"
    assert_field "Assigned for Zebra fund", with: "30"
    field.send_keys(:escape)
    assert_button "Edit assigned for Zebra fund: $0.00", exact: true
    grid_field
    assert_field "Assigned for Zebra fund", with: "0.00"
  end

  test "invalid text is kept with an inline error and nothing is saved; Escape restores" do
    field = grid_field
    field.set("0.004")
    field.send_keys(:enter)
    assert_text "Use at most 2 decimal places"
    assert_field "Assigned for Zebra fund", with: "0.004"
    assert_equal "true", find_field("Assigned for Zebra fund")["aria-invalid"]
    assert_equal 0, assigned
    find_field("Assigned for Zebra fund").send_keys(:escape)
    assert_no_field "Assigned for Zebra fund"
    assert_selector "button:focus", text: "$0.00"
    grid_field
    assert_field "Assigned for Zebra fund", with: "0.00"

    # Client and server share one amount ceiling.
    field = find_field("Assigned for Zebra fund")
    field.set("1000000000")
    field.send_keys(:enter)
    assert_text "That amount is too large"
    assert_field "Assigned for Zebra fund", with: "1000000000"
    assert_equal 0, assigned
    assert_nil AssignedExpression.parse("999999999.99").error
    assert_equal "That amount is too large", AssignedExpression.parse("1000000000").error
    assert_grid_fits_with_error("That amount is too large")
  end

  # #57 BUDGET-CANCEL-01 [reference T]: with $43.21 assigned, $10.00 available
  # and Ready to Assign $0.00, typing a new amount and pressing Escape before
  # committing keeps the saved amounts and sends no write. The marked capture
  # (fixtures/undocumented/assignments/assign_amount/cancel_escape.json)
  # confirms the same cancellation from a zero starting state; this test locks
  # the issue's vector with existing saved values. Coverage only: this
  # behavior already holds.
  test "Escape before committing keeps the saved assignment and sends no write" do
    account = Account.open!(budget: @plan, attributes: { "name" => "TEST Cash", "type" => "checking", "balance" => 43_210 })
    month = Date.current.beginning_of_month
    @category.month_category_for(month).update!(budgeted: 43_210)
    writer = TransactionWriter.new(@plan)
    writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601,
      "amount" => -33_210, "payee_name" => "Store", "category_id" => @category.public_id, "cleared" => "cleared"))
    visit users_budget_path(@plan.public_id)

    within(find("[data-testid='assigned-editor-#{@category.public_id}']", visible: :all).ancestor("tr")) do
      assert_selector "td[data-label='Assigned']", text: "$43.21"
      assert_selector "td[data-label='Available']", text: "$10.00"
    end
    assert_selector ".shell-pill-amount", text: "$0.00"
    assert_selector ".shell-pill-label", text: "All Money Assigned"

    assert_selector "[data-controller~=field][data-field-ready=true]", minimum: 1, visible: :all
    page.execute_script(<<~JS)
      window.__posts = 0;
      window.__realFetch = window.fetch;
      window.fetch = function(request, options) {
        const method = ((options && options.method) || (request && request.method) || "GET").toUpperCase();
        if (method !== "GET") window.__posts += 1;
        return window.__realFetch(request, options);
      };
    JS

    field = grid_field
    field.set("99")
    assert_field "Assigned for Zebra fund", with: "99"
    movements_before = @plan.money_movements.count
    field.send_keys(:escape)

    assert_no_field "Assigned for Zebra fund"
    assert_button "Edit assigned for Zebra fund: $43.21", exact: true
    within(find("[data-testid='assigned-editor-#{@category.public_id}']", visible: :all).ancestor("tr")) do
      assert_selector "td[data-label='Assigned']", text: "$43.21"
      assert_selector "td[data-label='Available']", text: "$10.00"
    end
    assert_selector ".shell-pill-amount", text: "$0.00"
    assert_equal 0, page.evaluate_script("window.__posts")
    assert_equal movements_before, @plan.money_movements.count
    assert_equal 43_210, assigned

    # Reload: the saved values persist and the editor reopens on them.
    visit users_budget_path(@plan.public_id)
    assert_selector "[data-controller~=field][data-field-ready=true]", minimum: 1, visible: :all
    within(find("[data-testid='assigned-editor-#{@category.public_id}']", visible: :all).ancestor("tr")) do
      assert_selector "td[data-label='Assigned']", text: "$43.21"
      assert_selector "td[data-label='Available']", text: "$10.00"
    end
    assert_selector ".shell-pill-amount", text: "$0.00"
    grid_field
    assert_field "Assigned for Zebra fund", with: "43.21"
  end

  test "phone layout keeps Activity visible with 44px controls and no sideways scroll" do
    page.driver.browser.manage.window.resize_to(390, 844)
    visit users_budget_path(@plan.public_id)
    assert_selector "td[data-label=Activity]", minimum: 2, visible: true
    assert_equal false, page.evaluate_script("document.documentElement.scrollWidth > document.documentElement.clientWidth")
    assert_operator first(".budget-grid__assigned-amount").native.rect.height, :>=, 44
    grid_field
    [ ".budget-grid input.field__input", ".budget-grid td a" ].each do |selector|
      element = first(selector)
      assert_operator element.native.rect.height, :>=, 44, selector
    end

    # Cover Overspending (#57 MONEY-04) on the phone: the link is a 44px target and
    # a native click through the cover page moves the whole deficit.
    month = Date.current.beginning_of_month
    group = @plan.category_groups.find_by!(name: "Everyday")
    over = group.categories.create!(budget: @plan, name: "Overspent fund")
    source = group.categories.create!(budget: @plan, name: "Source fund")
    account = @plan.accounts.create!(name: "Checking", type: "checking", balance: 1_000_000)
    @plan.transactions.create!(account: account, date: month, amount: -43_210, category: over).apply_amounts!(1)
    MonthAssignment.set!(budget: @plan, category: source, month: month, amount: 100_000, user: @user)
    visit users_budget_path(@plan.public_id)
    link = find("a[aria-label='Cover overspending for Overspent fund']")
    assert_operator link.native.rect.height, :>=, 44
    # Native click, but with the link centred so it is not at the window edge.
    page.execute_script("arguments[0].scrollIntoView({ block: 'center' })", link)
    install_input_log
    settled_click_link "Cover", name: "Cover overspending link"
    with_input_diagnostics("Cover overspending for Overspent fund") { assert_text "overspent by $43.21" }
    assert_equal false, page.evaluate_script("document.documentElement.scrollWidth > document.documentElement.clientWidth")
    [ "select#cover_source", "button", "a.btn" ].each do |selector|
      all("main #{selector}, .plan-settings #{selector}").each { |element| assert_operator element.native.rect.height, :>=, 44, selector }
    end
    click_button "Cover $43.21"
    assert_text "Overspent fund overspending of $43.21 covered from Source fund."
    assert_equal [ 43_210, 0 ], [ over.month_category_for(month).reload.budgeted, CoverOverspending.deficit(@plan, over, month) ]
    assert_equal 56_790, source.month_category_for(month).reload.budgeted
  end
end
