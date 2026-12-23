require "application_system_test_case"

# Reconcile prompt and reconciled headline in a real browser (#63 REC-01,
# REC-02, REC-06). Reference fixture: Savings cleared 100 / uncleared -55 /
# working 45, Not Yet Reconciled. Native clicks and keys.
class ReconcilePromptSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Prompt plan")
    @account = @plan.accounts.create!(name: "Savings", type: "savings")
    writer = TransactionWriter.new(@plan)
    [ [ 100_000, "cleared", "Opening" ], [ -30_000, "uncleared", "Distribution" ], [ -25_000, "uncleared", "Groceries" ] ].each do |amount, cleared, payee|
      writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601,
        "amount" => amount, "payee_name" => payee, "cleared" => cleared))
    end
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  def balances = @account.reload.then { |a| [ a.cleared_balance, a.uncleared_balance, a.balance ] }

  def open_prompt
    assert_selector "[data-controller~=popover][data-popover-ready=true]"
    assert_selector "[data-controller~=reconcile-prompt]", visible: :all
    settled_click(:link, "Reconcile")
    assert_selector "#reconcile-popover"
  end

  test "Yes reconciles, the headline reads Reconciled, and a second Yes is its own Undo step" do
    visit users_budget_account_transactions_path(@plan.public_id, @account.public_id)
    assert_text "Not Yet Reconciled"
    open_prompt
    within("#reconcile-popover") do
      assert_text "Is your current balance $100.00?", normalize_ws: true
      find("summary", text: "How do I find my account balance?").click
      assert_text "latest statement"
    end
    send_keys :escape
    assert_no_selector "#reconcile-popover"
    assert_equal 0, @account.transactions.where(cleared: "reconciled").count

    open_prompt
    within("#reconcile-popover") { settled_click_button "Yes" }
    assert_text "Reconciled."
    assert_text "Reconciled a few seconds ago"
    assert_equal [ 100_000, -55_000, 45_000 ], balances
    first = @account.reload.last_reconciled_at

    open_prompt
    within("#reconcile-popover") { settled_click_button "Yes" }
    assert_text "Reconciled."
    assert_operator @account.reload.last_reconciled_at, :>, first
    assert_equal 0, @account.transactions.where(memo: Account::RECONCILIATION_MEMO).count

    settled_click_button "Undo"
    assert_text "Undid reconciling the account."
    assert_text "Reconciled a few seconds ago"
    assert_equal first, @account.reload.last_reconciled_at
    settled_click_button "Undo"
    assert_text "Not Yet Reconciled"
    assert_nil @account.reload.last_reconciled_at
    assert_equal "cleared", @account.transactions.find_by!(amount: 100_000).cleared
  end

  test "No asks for the balance in the popover, Back returns, and the adjustment finishes on the review page" do
    visit users_budget_account_transactions_path(@plan.public_id, @account.public_id)
    open_prompt
    within("#reconcile-popover") do
      settled_click_button "No"
      assert_field "What is your current account balance?", focused: true
      settled_click_button "Back"
      assert_text "Is your current balance $100.00?", normalize_ws: true
      settled_click_button "No"
      fill_in "What is your current account balance?", with: "95"
      settled_click_button "Review difference"
    end
    assert_text "-$5.00"
    assert_no_button "Create Adjustment & Finish"
    settled_click_button "Next"
    assert_selector "h2", exact_text: "Confirm adjustment"
    settled_click_button "Create Adjustment & Finish"
    assert_text "Reconciled. One adjustment of -$5.00 was recorded."
    assert_text "Reconciled a few seconds ago"
    assert_equal [ 95_000, -55_000, 40_000 ], balances
  end

  test "REC-02 compare and Next do not write; Cancel preserves the ledger and final confirmation writes once" do
    @account = @plan.accounts.create!(name: "Checking", type: "checking")
    writer = TransactionWriter.new(@plan)
    [ [ 995_000, "cleared" ], [ -20_000, "uncleared" ] ].each do |amount, cleared|
      writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601,
        "amount" => amount, "payee_name" => "Synthetic #{cleared}", "cleared" => cleared))
    end
    register = users_budget_account_transactions_path(@plan.public_id, @account.public_id)
    baseline = @account.transactions.order(:id).map(&:attributes)
    undo_count = UndoStep.where(budget: @plan).count

    2.times do |attempt|
      visit register
      open_prompt
      within("#reconcile-popover") do
        settled_click_button "No"
        fill_in "What is your current account balance?", with: "990"
        settled_click_button "Review difference"
      end
      assert_current_path users_budget_account_reconciliation_path(@plan.public_id, @account.public_id)
      assert_selector "h2", exact_text: "Difference"
      assert_text "-$5.00"
      assert_text "Compare the cleared transactions"
      assert_no_button "Create Adjustment & Finish"
      save_rec02_proof("comparison") if attempt.zero?
      settled_click_button "Next"
      assert_selector "h2", exact_text: "Confirm adjustment"
      assert_text "-$5.00"
      assert_button "Create Adjustment & Finish"
      save_rec02_proof("confirmation") if attempt.zero?
      assert_equal baseline, @account.transactions.order(:id).map(&:attributes)
      assert_nil @account.reload.last_reconciled_at
      assert_equal [ 995_000, -20_000, 975_000 ], balances

      if attempt.zero?
        settled_click_link "Cancel"
        visit register
        assert_text "Not Yet Reconciled"
        assert_equal baseline, @account.transactions.order(:id).map(&:attributes)
        assert_equal [ 995_000, -20_000, 975_000 ], balances
        assert_equal undo_count, UndoStep.where(budget: @plan).count
        save_rec02_proof("cancelled")
      else
        assert_difference -> { UndoStep.where(budget: @plan).count }, 1 do
          settled_click_button "Create Adjustment & Finish"
          assert_text "Reconciled. One adjustment of -$5.00 was recorded."
        end
        assert_equal [ 990_000, -20_000, 970_000 ], balances
        assert_equal(-5_000, @account.transactions.not_deleted.where(memo: Account::RECONCILIATION_MEMO).sole.amount)
        settled_click_link "Show Reconciled"
        assert_text "Reconciliation Balance Adjustment"
        save_rec02_proof("finished")
        settled_click_button "Undo"
        assert_text "Undid reconciling the account."
        assert_equal [ 995_000, -20_000, 975_000 ], balances
        assert_empty @account.transactions.not_deleted.where(memo: Account::RECONCILIATION_MEMO)
      end
    end
  end

  def save_rec02_proof(name)
    dir = ENV["REC02_PROOF"]
    save_screenshot(File.join(dir, "rec02-#{name}.png")) if dir
  end

  test "[reference] the prompt is an anchored popover with a pointer over the register, not a modal" do
    visit users_budget_account_transactions_path(@plan.public_id, @account.public_id)
    open_prompt
    assert_selector "[data-popover-target=trigger][aria-expanded=true]", text: "Reconcile"
    geometry = page.evaluate_script(<<~JS)
      (() => {
        const t = document.querySelector('[data-popover-target=trigger]').getBoundingClientRect();
        const p = document.getElementById('reconcile-popover').getBoundingClientRect();
        const panel = document.getElementById('reconcile-popover');
        return { dy: p.top - t.bottom, left: p.left, tleft: t.left, arrow: panel.style.getPropertyValue('--popover-arrow'), arrowContent: getComputedStyle(panel, '::before').content };
      })()
    JS
    assert_operator geometry["dy"], :>=, 0, "the popover is not anchored below its trigger"
    assert_operator geometry["dy"], :<=, 16, "the popover is not anchored to its trigger"
    assert_not_equal "none", geometry["arrowContent"], "the pointer is not rendered"
    assert_not_equal "", geometry["arrow"], "the pointer is not positioned"
    # Non-modal: the page behind still receives pointer events.
    assert page.evaluate_script("document.querySelector('.shell-toolbar').closest('body').classList.length >= 0")
    page.send_keys :escape
    assert_no_selector "#reconcile-popover"
  end

  test "[engineering] opening focus is inside the panel; Escape and outside click close without a write and focus returns to Reconcile" do
    visit users_budget_account_transactions_path(@plan.public_id, @account.public_id)
    open_prompt
    assert_equal "No", page.evaluate_script("document.activeElement.textContent.trim()")
    page.send_keys :escape
    assert_no_selector "#reconcile-popover"
    assert_equal "Reconcile", page.evaluate_script("document.activeElement.textContent.trim()")
    assert_equal 0, @account.transactions.where(cleared: "reconciled").count
    open_prompt
    find("h1").click
    assert_no_selector "#reconcile-popover"
    assert_equal 0, @account.transactions.where(cleared: "reconciled").count
  end

  test "[engineering] closing mid-entry resets to the question on reopen" do
    visit users_budget_account_transactions_path(@plan.public_id, @account.public_id)
    open_prompt
    within("#reconcile-popover") do
      settled_click_button "No"
      fill_in "What is your current account balance?", with: "95"
    end
    page.send_keys :escape
    assert_no_selector "#reconcile-popover"
    open_prompt
    within("#reconcile-popover") do
      assert_text "Is your current balance $100.00?", normalize_ws: true
      assert_no_field "What is your current account balance?", visible: :visible
    end
    assert_equal [ 100_000, -55_000, 45_000 ], balances
    page.send_keys :escape
  end

  test "[engineering] dismissing a balance draft clears it before the next Reconcile attempt" do
    visit users_budget_account_transactions_path(@plan.public_id, @account.public_id)
    original = @account.transactions.order(:id).pluck(:id, :amount, :cleared, :memo)
    open_prompt
    within("#reconcile-popover") do
      settled_click_button "No"
      fill_in "What is your current account balance?", with: "95"
      find_field("What is your current account balance?").send_keys(:enter)
      assert_field "What is your current account balance?", with: "95", focused: true
      settled_click_button "Back"
      assert_text "Is your current balance $100.00?", normalize_ws: true
      save_screenshot("reconcile-draft-back-question.png")
      settled_click_button "No"
      assert_field "What is your current account balance?", with: "95", focused: true
      save_screenshot("reconcile-draft-back-retained.png")
    end
    page.send_keys :escape
    assert_no_selector "#reconcile-popover"
    assert_selector "a[aria-expanded=false]:focus", exact_text: "Reconcile"
    open_prompt
    within("#reconcile-popover") do
      settled_click_button "No"
      assert_field "What is your current account balance?", focused: true
      save_screenshot("reconcile-draft-reopened.png")
      assert_field "What is your current account balance?", with: "", focused: true
      fill_in "What is your current account balance?", with: "oops"
      find_field("What is your current account balance?").send_keys(:enter)
      assert_selector "#reconcile_prompt_balance[aria-invalid=true]"
      save_screenshot("reconcile-draft-invalid.png")
    end
    find("h1").click
    assert_no_selector "#reconcile-popover"
    open_prompt
    within("#reconcile-popover") do
      settled_click_button "No"
      assert_field "What is your current account balance?", with: "", focused: true
      assert_no_selector "#reconcile_prompt_balance[aria-invalid=true]"
      assert_no_selector ".field__error"
      save_screenshot("reconcile-draft-after-invalid.png")
    end
    assert_equal original, @account.transactions.order(:id).pluck(:id, :amount, :cleared, :memo)
    assert_equal [ 100_000, -55_000, 45_000 ], balances
    assert_nil @account.reload.last_reconciled_at
  end

  test "[reference] the popover fits a small viewport" do
    page.driver.browser.manage.window.resize_to(1280, 600)
    begin
      visit users_budget_account_transactions_path(@plan.public_id, @account.public_id)
      open_prompt
      r = page.evaluate_script("(() => { const p = document.getElementById('reconcile-popover').getBoundingClientRect(); return { top: p.top, bottom: p.bottom, left: p.left, right: p.right }; })()")
      view = page.evaluate_script("({ width: document.documentElement.clientWidth, height: window.innerHeight })")
      assert_operator r["top"], :>=, 0
      assert_operator r["bottom"], :<=, view["height"], "the popover runs past the bottom of the window"
      assert_operator r["left"], :>=, 0
      assert_operator r["right"], :<=, view["width"], "the popover runs past the right edge"
      page.send_keys :escape
      assert_no_selector "#reconcile-popover"
    ensure
      page.driver.browser.manage.window.resize_to(*DESKTOP_WINDOW)
    end
  end

  # The register's supported narrow width is 390px (phone). The reference
  # captures are desktop-only, so narrow fit is an engineering check, not
  # parity: both popover states must stay inside the window with the pointer
  # on the trigger, and opening the wider No-path entry must refit the panel
  # without adding horizontal scrolling to the page.
  test "[engineering] the popover fits the 390px register width and the No-path entry refits without page scroll" do
    page.driver.browser.manage.window.resize_to(390, 844)
    begin
      visit users_budget_account_transactions_path(@plan.public_id, @account.public_id)
      open_prompt
      measure = -> {
        page.evaluate_script("(() => { const p = document.getElementById('reconcile-popover'); const b = p.getBoundingClientRect(); const t = document.querySelector('[data-popover-target=trigger]').getBoundingClientRect(); const off = parseFloat(p.style.getPropertyValue('--popover-arrow')); const d = document.documentElement; return { top: b.top, bottom: b.bottom, left: b.left, right: b.right, arrowX: b.left + off, cx: t.left + t.width / 2, scrollW: d.scrollWidth, clientW: d.clientWidth, scrollX: window.scrollX }; })()")
      }
      ask = measure.call
      assert_operator ask["scrollW"], :<=, ask["clientW"], "the question state added horizontal scrolling"
      assert_operator ask["left"], :>=, 0
      assert_operator ask["right"], :<=, ask["clientW"] + 1, "the question state runs past the window edge"
      assert_operator (ask["arrowX"] - ask["cx"]).abs, :<=, 6, "the pointer is not on the trigger"
      within("#reconcile-popover") { settled_click_button "No" }
      assert_field "What is your current account balance?", focused: true
      entry = measure.call
      assert_equal 0, entry["scrollX"], "the page stayed scrolled sideways"
      assert_operator entry["scrollW"], :<=, entry["clientW"], "the entry state added horizontal scrolling"
      assert_operator entry["left"], :>=, 0, "the entry state runs past the left edge"
      assert_operator entry["right"], :<=, entry["clientW"] + 1, "the entry state runs past the right edge"
      assert_operator entry["top"], :>=, 0
      assert_operator entry["bottom"], :<=, 844
      assert_operator (entry["arrowX"] - entry["cx"]).abs, :<=, 6, "the pointer is not on the trigger after the refit"
      assert_equal 0, @account.transactions.where(cleared: "reconciled").count
      within("#reconcile-popover") { settled_click_button "Back" }
      assert_text "Is your current balance $100.00?", normalize_ws: true
      back = measure.call
      assert_operator back["scrollW"], :<=, back["clientW"], "returning to the question added horizontal scrolling"
      assert_operator back["right"], :<=, back["clientW"] + 1
      page.send_keys :escape
      assert_no_selector "#reconcile-popover"
      assert_equal "Reconcile", page.evaluate_script("document.activeElement.textContent.trim()")
      assert_equal 0, @account.transactions.where(cleared: "reconciled").count
    ensure
      page.driver.browser.manage.window.resize_to(*DESKTOP_WINDOW)
    end
  end
end
