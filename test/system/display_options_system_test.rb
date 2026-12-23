require "application_system_test_case"

# #59 VIEW-04 (Display Options: Dark theme, Match System, Differentiate Without
# Color, Progress Bars) and VIEW-05 (Hide Amounts warning, masking across the
# shell, Unhide restores exact values) in a real browser, opened from the plan
# menu. Synthetic data, real records.
class DisplayOptionsSystemTest < ApplicationSystemTestCase
  KEYS = %w[budgetify.theme budgetify.tableBars budgetify.balanceStyle budgetify.hideAmounts].freeze
  MASK = "•••••".freeze

  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Display plan")
    @plan.categories.where(internal: false).update_all(deleted: true)
    @plan.category_groups.where(internal: false).update_all(deleted: true)
    @cash = Account.open!(budget: @plan, attributes: { "name" => "TEST Cash", "type" => "checking", "balance" => 1_234_560 })
    group = @plan.category_groups.create!(name: "Needs")
    @groceries = group.categories.create!(budget: @plan, name: "Groceries", goal_type: "NEED", goal_cadence: 1, goal_target: 400_000)
    fun = group.categories.create!(budget: @plan, name: "Fun money")
    MonthAssignment.set!(budget: @plan, category: @groceries, month: Date.current.beginning_of_month, amount: 143_210, user: @user)
    writer = TransactionWriter.new(@plan)
    writer.persist_new!(writer.build("account_id" => @cash.public_id, "date" => Date.current.iso8601, "amount" => -12_340,
      "payee_name" => "Cinema", "category_id" => fun.public_id, "cleared" => "uncleared"))
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    clear_preferences
    visit_plan
  end

  # Preferences live in this browser's localStorage, which outlives one test.
  teardown do
    clear_preferences
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [])
  rescue StandardError
    nil
  end

  def clear_preferences
    page.execute_script("#{KEYS.to_json}.forEach((k) => window.localStorage.removeItem(k))")
  end

  def visit_plan
    visit users_budget_path(@plan.public_id)
    wait_for_shell
  end

  def wait_for_shell
    page.document.synchronize do
      ready = page.evaluate_script(<<~JS)
        !!window.Stimulus && ["dialog", "display-options", "amount-privacy"].every((id) =>
          window.Stimulus.getControllerForElementAndIdentifier(document.body, id))
      JS
      raise Capybara::ExpectationNotMet, "shell controllers not connected" unless ready
    end
  end

  def root_attr(name) = page.evaluate_script("document.documentElement.getAttribute(#{name.to_json})")

  def open_plan_menu
    assert_selector "#plan-menu-trigger[aria-expanded=false]"
    settled_click_button_until("plan-menu-trigger", name: "plan menu trigger") { page.has_selector?("#plan-menu:not([hidden])", wait: 0) }
  end

  def open_display_options
    open_plan_menu
    within("#plan-menu") do
      settled_click_button_until("Display Options") { page.document.has_selector?("#display-options-dialog[open]", wait: 0) }
    end
    assert_selector "#display-options-dialog[open]"
  end

  def choose_option(group, label)
    within("#display-options-dialog") { within(:fieldset, group) { find(:radio_button, label, visible: :all).click } }
  end

  def apply
    within("#display-options-dialog") do
      settled_click_button_until("Apply") { page.document.has_no_selector?("#display-options-dialog[open]", visible: :all, wait: 0) }
    end
  end

  def checked_options
    within("#display-options-dialog") { all("input[type=radio]:checked", visible: :all).map { |r| r.find(:xpath, "..").text } }
  end

  def pill_style(kind, property)
    page.evaluate_script("getComputedStyle(document.querySelector('.budget-grid .status-pill--#{kind}'))[#{property.to_json}]")
  end

  def pill_glyph(kind)
    page.evaluate_script("getComputedStyle(document.querySelector('.budget-grid .status-pill--#{kind}'), '::before').content")
  end

  def page_background = page.evaluate_script("getComputedStyle(document.body).backgroundColor")

  test "VIEW-04 Dark and Differentiate Without Color apply on Apply only and survive reload" do
    light_background = page_background
    open_display_options
    assert_equal [ "Default", "On", "Default" ], checked_options
    assert_equal "light", find("#display-options-dialog input[name=display_theme]:focus", visible: :all).value

    choose_option "Theme", "Dark"
    choose_option "Balance Style", "Differentiate Without Color"
    within("#display-options-dialog") { click_button "Cancel" }
    assert_no_selector "#display-options-dialog[open]"
    assert_equal "light", root_attr("data-theme")
    assert_nil root_attr("data-balance-style")

    open_display_options
    assert_equal [ "Default", "On", "Default" ], checked_options, "Cancel discarded the draft"
    choose_option "Theme", "Dark"
    find("#display-options-dialog").send_keys(:escape)
    assert_no_selector "#display-options-dialog[open]"
    assert_equal "light", root_attr("data-theme")

    # Default balance style: filled pills with no outline; the glyphs are there in both styles.
    assert_equal "rgba(0, 0, 0, 0)", pill_style(:negative, "borderTopColor")
    assert_equal "rgb(191, 46, 59)", pill_style(:negative, "backgroundColor")

    # Default theme + Differentiate Without Color: a black outline and a darker negative fill.
    open_display_options
    choose_option "Balance Style", "Differentiate Without Color"
    apply
    assert_equal "light", root_attr("data-theme")
    assert_equal "rgb(0, 0, 0)", pill_style(:negative, "borderTopColor")
    assert_equal "rgb(145, 35, 51)", pill_style(:negative, "backgroundColor")
    assert_equal "rgb(251, 228, 142)", pill_style(:underfunded, "backgroundColor")

    open_display_options
    choose_option "Theme", "Dark"
    choose_option "Balance Style", "Differentiate Without Color"
    apply
    assert_equal "dark", root_attr("data-theme")
    assert_equal "alternative", root_attr("data-balance-style")
    assert_not_equal light_background, page_background
    # Dark + alternative: a white outline, a stronger negative fill, and the sign glyphs.
    assert_equal "rgb(255, 255, 255)", pill_style(:negative, "borderTopColor")
    assert_equal "rgb(255, 255, 255)", pill_style(:underfunded, "borderTopColor")
    assert_equal "rgb(191, 46, 59)", pill_style(:negative, "backgroundColor")
    assert_equal "rgb(246, 201, 29)", pill_style(:underfunded, "backgroundColor")
    assert_equal '"✕"', pill_glyph(:negative)
    assert_equal '"!"', pill_glyph(:underfunded)
    assert_selector ".budget-grid .status-pill--negative", text: "-$12.34"

    visit_plan
    assert_equal "dark", root_attr("data-theme")
    assert_equal "alternative", root_attr("data-balance-style")
    open_display_options
    assert_equal [ "Dark", "On", "Differentiate Without Color" ], checked_options
    assert_equal "dark", find("#display-options-dialog input[name=display_theme]:focus", visible: :all).value

    # The register keeps the choice too.
    visit users_budget_account_transactions_path(@plan.public_id, @cash.public_id)
    assert_equal "dark", root_attr("data-theme")

    visit_plan
    open_display_options
    choose_option "Theme", "Default"
    choose_option "Balance Style", "Default"
    apply
    assert_equal "light", root_attr("data-theme")
    assert_nil root_attr("data-balance-style")
    assert_equal light_background, page_background
    assert_equal "rgba(0, 0, 0, 0)", pill_style(:negative, "borderTopColor")
  end

  test "VIEW-04 Match System follows the operating system theme, live" do
    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [ { name: "prefers-color-scheme", value: "dark" } ])
    open_display_options
    choose_option "Theme", "Match System"
    apply
    assert_equal "system", root_attr("data-theme-choice")
    assert_equal "dark", root_attr("data-theme")

    page.driver.browser.execute_cdp("Emulation.setEmulatedMedia", features: [ { name: "prefers-color-scheme", value: "light" } ])
    page.document.synchronize { raise Capybara::ExpectationNotMet, "theme did not follow" unless root_attr("data-theme") == "light" }

    visit_plan
    assert_equal "light", root_attr("data-theme")
    open_display_options
    assert_equal "Match System", checked_options.first
  end

  test "DISPLAY-BARS-01 Progress Bars Off and On from Display Options" do
    amounts = all("td.data-table__money", visible: true).map(&:text)
    assert_selector ".budget-grid__meter", visible: true
    open_display_options
    choose_option "Progress Bars", "Off"
    apply
    assert_no_selector ".budget-grid__meter", visible: true
    assert_no_text "more needed this month"
    assert_not find_field("Progress bars").checked?
    assert_equal amounts, all("td.data-table__money", visible: true).map(&:text)

    visit_plan
    assert_no_selector ".budget-grid__meter", visible: true
    open_display_options
    assert_equal "Off", checked_options.second
    choose_option "Progress Bars", "On"
    apply
    assert_selector ".budget-grid__meter", visible: true
    assert find_field("Progress bars").checked?
  end

  def open_hide_warning
    open_plan_menu
    within("#plan-menu") do
      settled_click_button_until("Hide Amounts") { page.document.has_selector?("#hide-amounts-dialog[open]", wait: 0) }
    end
  end

  def assert_amounts_visible
    within(".app-shell-sidebar") { assert_selector ".app-shell-account", text: /TEST Cash\s*\$1,222\.22/ }
    assert_selector ".shell-pill-amount", text: "$1,091.35"
    assert_selector ".budget-grid .status-pill--negative", text: "-$12.34"
    assert_selector ".budget-grid .status-pill--underfunded", text: "$143.21"
    assert_text "$143.21 assigned of $400.00 monthly target"
    assert_no_text MASK
  end

  # #342: the Assigned amount is a button until it is opened as an editor.
  def assigned_button = find("button[data-testid='assigned-editor-#{@groceries.public_id}']")

  def assigned_field = find_field("Assigned for Groceries", visible: :all)

  def assert_amounts_masked
    assert_text MASK
    within(".app-shell-sidebar") { assert_selector ".app-shell-account", text: /TEST Cash\s*#{MASK}/ }
    assert_selector ".shell-pill-amount", exact_text: MASK
    assert_selector ".budget-grid .status-pill--negative", text: MASK
    assert_text "#{MASK} assigned of #{MASK} monthly target"
    %w[$1,222.22 $1,091.35 -$12.34 $143.21 $400.00 $256.79].each { |amount| assert_no_text amount }
    assert_includes assigned_button.text(:all), MASK
    assert find_field("Assigned for Groceries", visible: :all, readonly: true)
  end

  test "VIEW-05 Hide Amounts warns, masks every surface, and Unhide restores exact values" do
    assert_amounts_visible
    open_hide_warning
    within("#hide-amounts-dialog") do
      assert_selector "h2", text: "Hide Amounts"
      assert_text "While amounts are hidden, amount edits are not saved."
      assert_equal "Cancel", page.evaluate_script("document.activeElement.textContent.trim()")
      click_button "Cancel"
    end
    assert_no_selector "#hide-amounts-dialog[open]"
    assert_nil root_attr("data-hide-amounts")
    assert_amounts_visible

    open_hide_warning
    find("#hide-amounts-dialog").send_keys(:escape)
    assert_no_selector "#hide-amounts-dialog[open]"
    assert_amounts_visible

    open_hide_warning
    within("#hide-amounts-dialog") do
      settled_click_button_until("Continue") { page.document.has_no_selector?("#hide-amounts-dialog[open]", visible: :all, wait: 0) }
    end
    assert_equal "on", root_attr("data-hide-amounts")
    assert_amounts_masked
    assert_selector "#plan-menu button", text: "Unhide Amounts", visible: :all

    # Amount edits are not saved: the opened editor is locked, and Enter keeps the stored value.
    assigned_button.click
    field = find_field("Assigned for Groceries", readonly: true)
    field.send_keys("999")
    assert_equal "143.21", field.value
    field.send_keys(:enter)
    assert_text "Groceries assigned #{MASK}."
    assert_equal 143_210, @groceries.month_category_for(Date.current.beginning_of_month).reload.budgeted
    assert_amounts_masked

    # Reload, the register and Reflect stay hidden.
    visit_plan
    assert_amounts_masked
    visit users_budget_account_transactions_path(@plan.public_id, @cash.public_id)
    assert_text "Cinema"
    assert_text MASK
    assert_no_text "-$12.34"
    assert_no_text "$1,234.56"
    visit users_budget_reflect_path(@plan.public_id)
    assert_text "Total spending"
    assert_text MASK
    assert_no_text "$12.34"

    # Leave the hidden plan page by a Turbo link, unhide on Reflect, then go
    # Back: the page Turbo cached while hidden comes back with exact values.
    visit_plan
    assert_amounts_masked
    within(".app-shell-nav") { settled_click_link "Reflect" }
    assert_current_path users_budget_reflect_path(@plan.public_id)
    wait_for_shell
    open_plan_menu
    within("#plan-menu") do
      settled_click_button_until("Unhide Amounts") { page.document.has_no_selector?("html[data-hide-amounts]", wait: 0) }
    end
    assert_text "$12.34"
    assert_selector "#plan-menu button", text: "Hide Amounts", visible: :all
    page.go_back
    assert_current_path users_budget_path(@plan.public_id)
    wait_for_shell
    assert_amounts_visible
    assert_includes assigned_button.text(:all), "$143.21"
    assert_equal "143.21", assigned_field.value
    assert_not assigned_field.readonly?
    assert_equal 143_210, @groceries.month_category_for(Date.current.beginning_of_month).reload.budgeted

    # Reload keeps amounts shown.
    visit_plan
    assert_amounts_visible
  end

  # Turbo caches a page with its real text put back, a moment before it swaps in
  # the next one. Nothing may be paintable in that gap.
  test "VIEW-05 a Turbo visit never shows real amounts while they are hidden" do
    page.execute_script("window.localStorage.setItem('budgetify.hideAmounts', 'on')")
    visit_plan
    assert_amounts_masked
    page.execute_script(<<~JS)
      window.__leaks = [];
      const check = (when) => {
        const shell = document.querySelector(".app-shell");
        if (!shell || !shell.textContent.includes("$1,222.22")) return;
        const style = getComputedStyle(shell);
        if (style.visibility !== "hidden" && style.opacity !== "0") window.__leaks.push(when);
      };
      document.addEventListener("turbo:before-cache", () => queueMicrotask(() => check("before-cache")));
      document.addEventListener("turbo:before-render", () => check("before-render"));
      const frame = () => { check("frame"); requestAnimationFrame(frame); };
      requestAnimationFrame(frame);
    JS
    within(".app-shell-nav") { settled_click_link "Reflect" }
    assert_current_path users_budget_reflect_path(@plan.public_id)
    wait_for_shell
    assert_text MASK
    within(".app-shell-nav") { settled_click_link "Plan" }
    assert_current_path users_budget_path(@plan.public_id)
    wait_for_shell
    assert_amounts_masked
    assert_equal [], page.evaluate_script("window.__leaks")
  end

  test "VIEW-05 masks the loan progress percentages and restores their exact values" do
    loan = Account.open!(budget: @plan, attributes: { "name" => "Proof car loan", "type" => "autoLoan", "balance" => -9_750_000 })
    loan.update!(interest_rate: 7, minimum_payment: 300_000)
    loan.record_loan_payment!(from_account: @cash, amount: 400_000, date: Date.current)
    snapshot = -> { [ loan.reload.balance, @cash.reload.balance, loan.transactions.not_deleted.order(:id).pluck(:id, :date, :amount) ] }
    original = snapshot.call
    path = users_budget_account_transactions_path(@plan.public_id, loan.public_id)
    visit path
    wait_for_shell
    assert_selector ".loan-progress__paid", exact_text: "$343 (3.5%) Paid So Far"
    find(".loan-progress__summary").click
    assert_selector ".loan-progress__figure", exact_text: "$9,406 (96.5%)"
    assert_selector ".loan-stat", text: /7%\s+Interest Rate/
    save_screenshot("loan-progress-percent-shown.png")

    open_hide_warning
    within("#hide-amounts-dialog") do
      settled_click_button_until("Continue") { page.document.has_no_selector?("#hide-amounts-dialog[open]", visible: :all, wait: 0) }
    end
    assert_selector ".loan-progress__paid", text: MASK
    save_screenshot("loan-progress-percent-hidden.png")
    assert_selector ".loan-progress__paid", exact_text: "#{MASK} (#{MASK}) Paid So Far"
    assert_selector ".loan-progress__figure", exact_text: "#{MASK} (#{MASK})"
    assert_no_text "3.5%"
    assert_no_text "96.5%"
    assert_selector ".loan-progress__bar[aria-hidden=true] span[style='width: 3.5%']"
    assert_selector ".loan-stat", text: /7%\s+Interest Rate/

    page.refresh
    wait_for_shell
    assert_selector ".loan-progress__paid", exact_text: "#{MASK} (#{MASK}) Paid So Far"
    find(".loan-progress__summary").click unless has_selector?("details.loan-progress[open]", wait: 0)
    assert_selector ".loan-progress__figure", exact_text: "#{MASK} (#{MASK})"
    open_plan_menu
    within("#plan-menu") do
      settled_click_button_until("Unhide Amounts") { page.document.has_no_selector?("html[data-hide-amounts]", wait: 0) }
    end
    assert_selector ".loan-progress__paid", exact_text: "$343 (3.5%) Paid So Far"
    assert_selector ".loan-progress__figure", exact_text: "$9,406 (96.5%)"
    save_screenshot("loan-progress-percent-restored.png")
    assert_equal original, snapshot.call
  end

  test "VIEW-05 masks amounts in the plan's own currency format and leaves dates readable" do
    @plan.update!(date_format: "DD/MM/YYYY", currency_format: CurrencyFormat.default.storage_json.merge(
      "iso_code" => "EUR", "decimal_separator" => ",", "group_separator" => ".", "currency_symbol" => "€", "symbol_first" => false))
    path = users_budget_account_transactions_path(@plan.public_id, @cash.public_id)
    visit path
    wait_for_shell
    iso_date = Date.current.iso8601
    displayed_date = Date.current.strftime("%d/%m/%Y")
    assert_text "12,34€"
    assert_text "1.234,56€"
    within("tbody tr", text: "Cinema") { assert_selector "time[datetime='#{iso_date}']", exact_text: displayed_date }
    page.execute_script("window.localStorage.setItem('budgetify.hideAmounts', 'on')")
    visit path
    wait_for_shell
    assert_text MASK
    [ "12,34€", "1.234,56€", "$1,222.22", "-$12.34" ].each { |amount| assert_no_text amount }
    within("tbody tr", text: "Cinema") { assert_selector "time[datetime='#{iso_date}']", exact_text: displayed_date }
    assert_text "Cinema"
  end

  # F1 (#348 review): the choice is shared through localStorage, so a tab that
  # was already open must follow it on its next Turbo visit even though <html>
  # kept the attribute it had when it loaded.
  test "VIEW-05 Hide Amounts reaches a tab that was already open" do
    tab_a = current_window
    tab_b = open_new_window
    switch_to_window(tab_b)
    visit_plan
    assert_amounts_visible

    switch_to_window(tab_a)
    visit_plan
    open_hide_warning
    within("#hide-amounts-dialog") do
      settled_click_button_until("Continue") { page.document.has_no_selector?("#hide-amounts-dialog[open]", visible: :all, wait: 0) }
    end
    assert_equal "on", root_attr("data-hide-amounts")

    switch_to_window(tab_b)
    within(".app-shell-nav") { settled_click_link "Reflect" }
    assert_current_path users_budget_reflect_path(@plan.public_id)
    wait_for_shell
    assert_text MASK
    within(".app-shell-nav") { settled_click_link "Plan" }
    assert_current_path users_budget_path(@plan.public_id)
    wait_for_shell
    assert_amounts_masked
    assert_selector "#plan-menu button", text: "Unhide Amounts", visible: :all

    switch_to_window(tab_a)
    open_plan_menu
    within("#plan-menu") do
      settled_click_button_until("Unhide Amounts") { page.document.has_no_selector?("html[data-hide-amounts]", wait: 0) }
    end

    switch_to_window(tab_b)
    within(".app-shell-nav") { settled_click_link "Reflect" }
    assert_current_path users_budget_reflect_path(@plan.public_id)
    wait_for_shell
    assert_text "$12.34"
    within(".app-shell-nav") { settled_click_link "Plan" }
    assert_current_path users_budget_path(@plan.public_id)
    wait_for_shell
    assert_amounts_visible
    assert_selector "#plan-menu button", text: "Hide Amounts", visible: :all
  end

  # F2 (#348 review): sub-cent values are legal through the API, and their
  # "exact N.NNN" text is not in the plan's display precision. It must be masked
  # on the grid and on the Cover overspending page.
  test "VIEW-05 masks sub-cent exact values on the plan grid and the Cover page" do
    MonthAssignment.set!(budget: @plan, category: @groceries, month: Date.current.beginning_of_month, amount: 143_215, user: @user)
    group = @plan.category_groups.create!(name: "Extra")
    overspent = group.categories.create!(budget: @plan, name: "Big spend")
    writer = TransactionWriter.new(@plan)
    writer.persist_new!(writer.build("account_id" => @cash.public_id, "date" => Date.current.iso8601, "amount" => -143_215,
      "payee_name" => "Big spend", "category_id" => overspent.public_id, "cleared" => "uncleared"))

    visit_plan
    assert_selector ".budget-grid__exact", text: "exact 143.215"
    page.execute_script("window.localStorage.setItem('budgetify.hideAmounts', 'on')")
    visit_plan
    assert_text MASK
    assert_selector ".budget-grid__exact", text: MASK
    within(".budget-grid") { assert_no_text "143" }

    visit cover_users_budget_category_path(@plan.public_id, overspent.public_id)
    wait_for_shell
    assert_text MASK
    assert_selector "button.btn--primary", text: MASK
    [ "143.215", "143.22" ].each { |amount| assert_no_text amount }
  end

  # F3 (#348 review): a plan can hide the symbol and show zero decimal digits
  # (JPY-style). Amounts are then plain integers, which are still amounts.
  test "VIEW-05 masks zero-digit symbol-less amounts on the grid and in the register" do
    @plan.update!(currency_format: CurrencyFormat.default.storage_json.merge(
      "iso_code" => "JPY", "decimal_digits" => 0, "currency_symbol" => "¥", "display_symbol" => false))
    visit_plan
    assert_text "assigned of 400 monthly target"
    page.execute_script("window.localStorage.setItem('budgetify.hideAmounts', 'on')")
    visit_plan
    need_text = find(".budget-grid__need-text").text
    assert_includes need_text, "assigned of"
    assert_no_match(/\d/, need_text, "the target hint kept an amount: #{need_text.inspect}")
    within(".budget-grid") do
      all(".data-table__money, .status-pill").each do |cell|
        assert_no_match(/\d/, cell.text, "a grid amount stayed visible: #{cell.text.inspect}")
      end
    end

    visit users_budget_account_transactions_path(@plan.public_id, @cash.public_id)
    wait_for_shell
    assert_text "Cinema"
    all(".data-table__money").each do |cell|
      assert_no_match(/\d/, cell.text, "a register amount stayed visible: #{cell.text.inspect}")
    end
  end

  def hide_amounts
    page.execute_script("window.localStorage.setItem('budgetify.hideAmounts', 'on')")
  end

  # A category overspent by a sub-cent amount (legal through the API).
  def overspend_category(name, milliunits)
    category = @plan.category_groups.create!(name: "#{name} group").categories.create!(budget: @plan, name: name)
    writer = TransactionWriter.new(@plan)
    writer.persist_new!(writer.build("account_id" => @cash.public_id, "date" => Date.current.iso8601, "amount" => -milliunits,
      "payee_name" => name, "category_id" => category.public_id, "cleared" => "uncleared"))
    category
  end

  # A loan whose debt target (due the 15th) is below the monthly interest.
  def open_loan(target:, minimum: 300_000)
    category = @plan.category_groups.create!(name: "Debt").categories.create!(budget: @plan, name: "Loan payment")
    loan = Account.open!(budget: @plan, attributes: { "name" => "TEST Loan", "type" => "autoLoan", "balance" => -9_750_000,
      "interest_rate" => 6, "minimum_payment" => minimum })
    loan.update!(paired_category: category)
    MonthlyTarget.set_debt!(category, target, month: Date.current.beginning_of_month)
    category.update!(goal_day: 15)
    [ loan, category ]
  end

  def zero_digit_hidden_symbol!
    @plan.update!(currency_format: CurrencyFormat.default.storage_json.merge(
      "iso_code" => "JPY", "decimal_digits" => 0, "currency_symbol" => "¥", "display_symbol" => false))
  end

  # innerText, not Capybara's normalised text: a flex item of its own drops
  # the space before the amount and puts it on a new line.
  def rendered_label(selector) = find(selector).evaluate_script("this.innerText")

  # R1 (#348 re-review): the amount sits in the same run of text as the label.
  test "VIEW-05 Cover and Assign remaining buttons keep the space before the amount" do
    overspent = overspend_category("Big spend", 100_000)
    visit cover_users_budget_category_path(@plan.public_id, overspent.public_id)
    assert_equal "Cover $100.00", rendered_label("button.btn--primary")
    visit target_users_budget_category_path(@plan.public_id, @groceries.public_id)
    assert_equal "Assign remaining $256.79", find(".target-page button.btn--primary", text: "Assign remaining").evaluate_script("this.innerText")
  end

  # R2 (#348 re-review): a due day is not an amount.
  test "VIEW-05 a loan target hint keeps its due day and masks only the amount" do
    open_loan(target: 400_000)
    hide_amounts
    visit_plan
    assert_selector ".budget-grid__need-text", exact_text: "#{MASK} needed by the 15th"
  end

  # R3 (#348 re-review): only whole amounts are money elements.
  test "VIEW-05 money marking leaves names unmasked and the layout alone" do
    MonthAssignment.set!(budget: @plan, category: @groceries, month: Date.current.beginning_of_month, amount: 143_215, user: @user)
    match = @plan.category_groups.create!(name: "Work").categories.create!(budget: @plan, name: "401k match")
    MonthAssignment.set!(budget: @plan, category: match, month: Date.current.beginning_of_month, amount: 500_000, user: @user)
    overspent = overspend_category("Big spend", 143_220)

    visit_plan
    hint = find(".budget-grid__need-text", text: "assigned of")
    assert_not_equal "right", hint.evaluate_script("getComputedStyle(this).textAlign")
    pill = find(".budget-grid .status-pill", text: "exact 143.215")
    assert pill.evaluate_script(<<~JS), "the Available pill wrapped onto two lines"
      (() => { const [ a, b ] = [ this.querySelector(".money"), this.querySelector(".budget-grid__exact") ].map((e) => e.getBoundingClientRect());
               return b.left >= a.right && b.top < a.bottom })()
    JS

    path = cover_users_budget_category_path(@plan.public_id, overspent.public_id)
    visit path
    assert_not_equal "right", find("#cover_source").evaluate_script("getComputedStyle(this).textAlign")
    hide_amounts
    visit path
    wait_for_shell
    assert_selector "#cover_source option", exact_text: "401k match, #{MASK}"
  end

  # F2 (#348 re-review): flashes and warnings build plain strings.
  test "VIEW-05 masks exact sub-cent values in the flash and the loan warning" do
    MonthAssignment.set!(budget: @plan, category: @groceries, month: Date.current.beginning_of_month, amount: 143_215, user: @user)
    loan, = open_loan(target: 40_000, minimum: 300_005)
    hide_amounts
    visit target_users_budget_category_path(@plan.public_id, @groceries.public_id)
    wait_for_shell
    click_button "Assign remaining"
    assert_text "more to meet its target."
    assert_no_text "256.78"
    visit users_budget_account_transactions_path(@plan.public_id, loan.public_id)
    wait_for_shell
    assert_selector ".plan-settings__warning", text: MASK
    assert_no_match(/\d/, find(".plan-settings__warning").text)
  end

  # F3 (#348 re-review): zero digits and no symbol, so only marking tells an
  # amount from any other number.
  test "VIEW-05 masks zero-digit amounts on the loan warning, Spending Breakdown and Net Worth" do
    overspend_category("Plan 9", 143_000)
    loan, = open_loan(target: 40_000, minimum: 300_005)
    zero_digit_hidden_symbol!
    visit users_budget_account_transactions_path(@plan.public_id, loan.public_id)
    wait_for_shell
    assert_selector ".plan-settings__warning", text: "at least 49"
    hide_amounts
    visit users_budget_account_transactions_path(@plan.public_id, loan.public_id)
    wait_for_shell
    assert_selector ".plan-settings__warning", text: MASK
    assert_no_match(/\d/, find(".plan-settings__warning").text)

    visit users_budget_reflect_path(@plan.public_id)
    wait_for_shell
    %w[#reflect-total #reflect-monthly #reflect-daily].each { |id| assert_selector id, exact_text: MASK }
    assert_selector ".reflect-donut__hole strong", exact_text: MASK
    assert_selector ".reflect-legend li", text: "Plan 9: #{MASK} ("
    assert_no_selector ".reflect-legend li", text: /: \d/
    label = find("#reflect-chart")["aria-label"]
    assert_includes label, "Plan 9 #{MASK}"
    assert_includes label, "Total Spending #{MASK}."
    assert_no_match(/143|155/, label)

    visit users_budget_reflect_net_worth_path(@plan.public_id)
    wait_for_shell
    %w[#nw-total #nw-assets #nw-debts].each { |id| assert_selector id, exact_text: MASK }
    assert_selector "#nw-change", text: MASK
    axis = page.evaluate_script("[...document.querySelectorAll('#nw-chart text[text-anchor=end]')].map((t) => t.textContent)")
    assert axis.any?
    assert_equal [ MASK ], axis.uniq
    titles = page.evaluate_script("[...document.querySelectorAll('#nw-chart title')].map((t) => t.textContent)")
    assert titles.any?
    titles.each { |title| assert_match(/ \d{4}: #{MASK}\z/, title) }
    assert_match(%r{\ANet worth chart: (\d\d/\d\d #{MASK}(, )?)+\z}, find("#nw-chart")["aria-label"])
    all("table[aria-label='Net worth by month'] tbody td.data-table__money").each { |cell| assert_includes cell.text, MASK }
  end

  test "VIEW-05 masks Spending Breakdown shares without changing the report" do
    overspend_category("Plan 9", 37_020)
    overspend_category("Store return", -5_000)
    report = users_budget_reflect_path(@plan.public_id)
    ledger = @plan.transactions.not_deleted.order(:id).pluck(:id, :amount)
    balance = @cash.reload.balance
    visit report
    wait_for_shell
    assert_selector ".reflect-legend li", text: "Plan 9: $37.02 (75.0%)"
    assert_selector 'td[data-label="Share"]', exact_text: "25.0%"
    assert_selector 'td[data-label="Share"]', exact_text: "Refund"
    chart = find("#reflect-chart")["style"]

    open_hide_warning
    within("#hide-amounts-dialog") { click_button "Continue" }
    assert_selector "html[data-hide-amounts='on'][data-amounts-masked]"
    assert_selector ".reflect-legend li", text: "Plan 9: #{MASK} (#{MASK})"
    assert_no_selector ".reflect-legend li", text: /25\.0%|75\.0%/
    assert_selector 'td[data-label="Share"]', exact_text: MASK, count: 2
    assert_selector 'td[data-label="Share"]', exact_text: "Refund"
    assert_selector 'td[data-label="Transactions"]', exact_text: "1", count: 3
    assert_equal chart, find("#reflect-chart")["style"]

    visit report
    wait_for_shell
    assert_selector 'td[data-label="Share"]', exact_text: MASK, count: 2
    open_plan_menu
    within("#plan-menu") { click_button "Unhide Amounts" }
    assert_selector ".reflect-legend li", text: "Plan 9: $37.02 (75.0%)"
    assert_selector 'td[data-label="Share"]', exact_text: "25.0%"
    assert_selector 'td[data-label="Share"]', exact_text: "Refund"
    assert_equal chart, find("#reflect-chart")["style"]
    assert_equal ledger, @plan.transactions.not_deleted.order(:id).pluck(:id, :amount)
    assert_equal balance, @cash.reload.balance
  end

  # R4 (#348 review): counts and digits in category names are not amounts,
  # even inside a money cell.
  test "VIEW-05 keeps transaction counts and digits in category names readable" do
    categories = [ "401k match", "Plan 9" ].map { |name| overspend_category(name, 143_000) }
    zero_digit_hidden_symbol!
    hide_amounts

    visit_plan
    assert_selector ".budget-grid .status-pill", text: MASK
    categories.each do |category|
      button = find("button[data-testid='assigned-editor-#{category.public_id}']", visible: :all)
      assert_includes button.text(:all), "Edit assigned for #{category.name}: #{MASK}"
      assert_selector "label[for='assigned_#{category.public_id}']", visible: :all, exact_text: "Assigned for #{category.name}"
    end

    visit users_budget_reflect_path(@plan.public_id)
    wait_for_shell
    assert_selector "#reflect-total", exact_text: MASK
    counts = all("td[data-label='Transactions']").map(&:text)
    assert_equal [ "1" ], counts.uniq, "a transaction count was masked: #{counts.inspect}"
  end

  # F3 (#348 re-review): the other two report charts and their labels.
  test "VIEW-05 masks zero-digit amounts on Spending Trends and Income v Expense" do
    zero_digit_hidden_symbol!
    hide_amounts
    visit users_budget_reflect_trends_path(@plan.public_id)
    wait_for_shell
    %w[#trends-average #trends-total].each { |id| assert_selector id, exact_text: MASK }
    axis = page.evaluate_script("[...document.querySelectorAll('#trends-chart text[text-anchor=end]')].map((t) => t.textContent)")
    assert_equal [ MASK ], axis.uniq
    titles = page.evaluate_script("[...document.querySelectorAll('#trends-chart title')].map((t) => t.textContent)")
    assert titles.any?
    titles.each { |title| assert_includes title, MASK }
    assert_match(%r{\ASpending trends chart: (\d\d/\d\d #{MASK}(, )?)+\z}, find("#trends-chart")["aria-label"])

    visit users_budget_reflect_income_expense_path(@plan.public_id)
    wait_for_shell
    drill = first(".reflect-ive__drill")
    assert_equal MASK, drill.text
    assert_includes drill["aria-label"], "#{Date.current.strftime('%Y')}: #{MASK}. Show transactions"
    assert_selector "#ive-net-income td", exact_text: MASK
    # Column headers are months, not amounts.
    assert_selector ".reflect-ive th", text: Date.current.strftime("%b %Y").upcase
  end

  def contrast(selector)
    find(selector, match: :first).evaluate_script(<<~JS)
      (() => {
        const rgb = (c) => c.match(/[\\d.]+/g).map(Number);
        const lum = (c) => rgb(c).slice(0, 3).map((v) => v / 255).map((v) => v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4)
          .reduce((sum, v, i) => sum + v * [ 0.2126, 0.7152, 0.0722 ][i], 0);
        let bg = this;
        while (bg.parentElement && rgb(getComputedStyle(bg).backgroundColor)[3] === 0) bg = bg.parentElement;
        const [ a, b ] = [ lum(getComputedStyle(this).color), lum(getComputedStyle(bg).backgroundColor) ].sort((x, y) => y - x);
        return (a + 0.05) / (b + 0.05);
      })()
    JS
  end

  # F4 (#348 re-review).
  test "VIEW-04 the loan payoff note and the filter links are readable in both themes" do
    loan, = open_loan(target: 400_000)
    %w[light dark].each do |theme|
      page.execute_script("window.localStorage.setItem('budgetify.theme', #{theme.to_json})")
      visit users_budget_account_transactions_path(@plan.public_id, loan.public_id)
      assert_equal theme, root_attr("data-theme")
      assert_operator contrast(".loan-progress__footer"), :>=, 4.5, "payoff note, #{theme}"
      visit users_budget_reflect_path(@plan.public_id)
      visit users_budget_reflect_trends_path(@plan.public_id)
      first(".filter-picker > summary").click
      assert_operator contrast(".filter-picker__link"), :>=, 4.5, "Select All, #{theme}"
    end
  end

  # innerText of the sentence: exact wording and spacing with amounts shown,
  # then only the amount masked once Hide Amounts is on.
  def assert_amount_sentence(selector, shown, amount, masked = MASK)
    sentence = find(selector, text: shown)
    assert_equal shown, sentence.evaluate_script("this.innerText").squish
    assert_selector "#{selector} span.money", exact_text: amount
    open_hide_warning
    within("#hide-amounts-dialog") do
      settled_click_button_until("Continue") { page.document.has_no_selector?("#hide-amounts-dialog[open]", visible: :all, wait: 0) }
    end
    hidden = shown.sub(amount, masked)
    assert_selector selector, exact_text: hidden
    assert_equal hidden, find(selector, text: hidden).evaluate_script("this.innerText").squish
  end

  # Sentences that state an amount (#348): zero digits and no symbol, so only
  # the money element around the amount can mask it.
  test "VIEW-05 masks the amount in the assigned flash" do
    zero_digit_hidden_symbol!
    visit_plan
    assigned_button.click
    find_field("Assigned for Groceries").set("77")
    find_field("Assigned for Groceries").send_keys(:enter)
    assert_amount_sentence "p.plan-settings__notice", "Groceries assigned 77.", "77"
  end

  test "VIEW-05 masks the amount in the covered-overspending flash" do
    overspent = overspend_category("Plan 9", 100_000)
    zero_digit_hidden_symbol!
    visit cover_users_budget_category_path(@plan.public_id, overspent.public_id)
    wait_for_shell
    click_button "Cover 100"
    assert_amount_sentence "p.plan-settings__notice", "Plan 9 overspending of 100 covered from Groceries.", "100"
  end

  test "VIEW-05 masks the amount in the target flash" do
    zero_digit_hidden_symbol!
    visit target_users_budget_category_path(@plan.public_id, @groceries.public_id)
    wait_for_shell
    click_button "Assign remaining"
    assert_amount_sentence "p.plan-settings__notice", "Groceries assigned 257 (exact 256.790) more to meet its target.", "257 (exact 256.790)", "#{MASK} (#{MASK})"
  end

  test "VIEW-05 masks the amount in the auto-assign flash" do
    zero_digit_hidden_symbol!
    visit users_budget_auto_assign_path(@plan.public_id, kind: "underfunded")
    wait_for_shell
    click_button "Assign Money"
    assert_amount_sentence "p.plan-settings__notice", "Assigned 269 across 2 categories. Undo reverses it.", "269"
  end

  test "VIEW-05 category delete impact shows exact nonzero amounts and masks both values" do
    zero_digit_hidden_symbol!
    writer = TransactionWriter.new(@plan)
    writer.persist_new!(writer.build("account_id" => @cash.public_id, "date" => Date.current.iso8601,
      "amount" => -143_000, "payee_name" => "Impact check", "category_id" => @groceries.public_id, "cleared" => "uncleared"))
    visit_plan
    within("tr.data-table__row", text: "Groceries") do
      assert_selector "td[data-label=Available] .money", exact_text: "0"
      assert_selector "td[data-label=Available] .budget-grid__exact", exact_text: "exact 0.210"
    end
    visit edit_users_budget_category_path(@plan.public_id, @groceries.public_id)
    wait_for_shell
    selector = "#removal > p"
    shown = "1 transaction line, 0 scheduled items and 143 (exact 143.210) assigned in total will move to a replacement category."
    assert_selector selector, exact_text: shown
    assert_equal shown, find(selector).evaluate_script("this.innerText").squish
    within(selector) do
      assert_selector "span.money", exact_text: "143 (exact 143.210)"
    end
    save_screenshot("cat04_exact_delete_impact.png")

    open_hide_warning
    within("#hide-amounts-dialog") do
      settled_click_button_until("Continue") { page.document.has_no_selector?("#hide-amounts-dialog[open]", visible: :all, wait: 0) }
    end
    masked_amount = "#{MASK} (#{MASK})"
    hidden = "1 transaction line, 0 scheduled items and #{masked_amount} assigned in total will move to a replacement category."
    assert_selector selector, exact_text: hidden
    assert_equal hidden, find(selector).evaluate_script("this.innerText").squish
    within(selector) do
      assert_selector "span.money", exact_text: masked_amount, count: 1
      assert_no_text(/143|0\.210|exact/)
    end
    save_screenshot("cat04_exact_delete_impact_masked.png")
  end

  test "VIEW-05 masks a symbol-less close account adjustment and restores it on Unhide" do
    zero_digit_hidden_symbol!
    account = Account.open!(budget: @plan, attributes: { "name" => "Demo Savings", "type" => "savings", "balance" => 987_000 })
    path = edit_users_budget_account_path(@plan.public_id, account.public_id)
    original = [ account.reload.balance, account.closed?, account.transactions.not_deleted.pluck(:id, :amount).sort, @plan.reload.server_knowledge ]
    dialog = "#dlg-close-account"
    open_close = -> do
      settled_click_button_until("Close account") { page.has_selector?("#{dialog}[open]", wait: 0) }
      assert_selector "#{dialog}[open] button:focus", exact_text: "Cancel"
    end

    visit path
    wait_for_shell
    open_close.call
    within(dialog) do
      assert_text "An adjustment transaction will be created for -987."
      settled_click_button "Cancel"
    end
    assert_no_selector "#{dialog}[open]"

    open_hide_warning
    within("#hide-amounts-dialog") do
      settled_click_button_until("Continue") { page.document.has_no_selector?("#hide-amounts-dialog[open]", visible: :all, wait: 0) }
    end
    assert_equal "on", root_attr("data-hide-amounts")
    open_close.call
    save_screenshot "close-account-hide-amounts.png"
    within(dialog) do
      assert_text "An adjustment transaction will be created for #{MASK}."
      assert_no_text "987"
      assert_text "you can transfer it to another account before closing this one."
      settled_click_button "Cancel"
    end
    assert_no_selector "#{dialog}[open]"
    assert_selector "button[data-dialog-id='dlg-close-account']:focus"

    open_plan_menu
    within("#plan-menu") do
      settled_click_button_until("Unhide Amounts") { page.document.has_no_selector?("html[data-hide-amounts]", wait: 0) }
    end
    open_close.call
    within(dialog) do
      assert_text "An adjustment transaction will be created for -987."
      assert_no_text MASK
    end
    save_screenshot "close-account-unhide-amounts.png"
    within(dialog) { settled_click_button "Cancel" }
    assert_no_selector "#{dialog}[open]"
    assert_current_path path
    assert_equal original, [ account.reload.balance, account.closed?, account.transactions.not_deleted.pluck(:id, :amount).sort, @plan.reload.server_knowledge ]
  end

  test "VIEW-05 masks the amount in the Cover refusal" do
    overspent = overspend_category("Plan 9", 100_000)
    zero_digit_hidden_symbol!
    visit cover_users_budget_category_path(@plan.public_id, overspent.public_id)
    wait_for_shell
    MonthAssignment.set!(budget: @plan, category: @groceries, month: Date.current.beginning_of_month, amount: 5_000, user: @user)
    click_button "Cover 100"
    assert_amount_sentence ".plan-settings__errors p",
      "Groceries has only 5 available, less than the whole overspending. Nothing was changed.", "5"
  end
end
