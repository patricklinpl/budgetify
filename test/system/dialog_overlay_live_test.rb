require "application_system_test_case"

# #71 overlay geometry and safety, in production screens with real data (the
# preview contract is in dialog_primitives_system_test). Both screens use the
# shared primitives unchanged: no feature markup was edited for this.
#   - DLG-01 viewport fit and long content: the Fresh Start dialog, with a long
#     unbroken plan name, on a short window.
#   - DLG-07 focus restore: Edit Flags opens from a Flag menu item; when the
#     dialog closes, focus goes back to the Flag button, not to <body>.
class DialogOverlayLiveTest < ApplicationSystemTestCase
  LONG_NAME = "HouseholdBudgetForTheWholeFamilyIncludingEverySinkingFund2026".freeze

  setup do
    @user = users(:one)
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  def rect(selector)
    page.evaluate_script("(() => { const r = document.querySelector(#{selector.to_json}).getBoundingClientRect(); " \
      "return { top: r.top, bottom: r.bottom }; })()")
  end

  test "DLG-01 [reference] Fresh Start on a short window keeps its title and actions in view and wraps a long plan name" do
    plan = @user.budgets.create!(name: LONG_NAME)
    page.driver.browser.manage.window.resize_to(1280, 600)
    visit settings_users_budget_path(plan.public_id)
    assert_selector "[data-controller~=dialog][data-dialog-ready]"
    settled_click_button "Fresh Start…"
    assert_selector "dialog#dlg-fresh-start[open] .dialog__title", text: "Start fresh"
    height = page.evaluate_script("window.innerHeight")
    dialog = rect("dialog#dlg-fresh-start")
    assert_operator dialog["bottom"], :<=, height, "the dialog runs past the bottom of the window"
    footer = rect("dialog#dlg-fresh-start .dialog__footer")
    assert_operator footer["bottom"], :<=, dialog["bottom"] + 1, "the actions are cut off"
    assert_operator footer["top"], :>=, dialog["top"]
    assert page.evaluate_script("(() => { const b = document.querySelector('#dlg-fresh-start .dialog__body'); return b.scrollHeight > b.clientHeight; })()"),
      "the body does not scroll"
    assert page.evaluate_script("(() => { const d = document.getElementById('dlg-fresh-start'); return d.scrollWidth <= d.clientWidth; })()"),
      "the long plan name widened the dialog"
    # Opening focus is still the Cancel the view marks autofocus.
    assert_equal "Cancel", page.evaluate_script("document.activeElement.textContent.trim()")
    within("dialog#dlg-fresh-start") { settled_click_button "Cancel" }
    assert_no_selector "dialog[open]"
    assert_equal 1, @user.budgets.count
  ensure
    page.driver.browser.manage.window.resize_to(*DESKTOP_WINDOW)
  end

  test "DLG-07 [engineering] closing Edit Flags opened from the Flag menu returns focus to the Flag button" do
    plan = PlanLifecycle.create_plan(@user, name: "Flag plan")
    account = Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 10_000 })
    writer = TransactionWriter.new(plan)
    writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601, "amount" => -1200, "payee_name" => "Grocer", "cleared" => "uncleared"))
    visit users_budget_account_transactions_path(plan.public_id, account.public_id)
    find("input[aria-label='Select transaction #{Date.current.iso8601} Grocer']").click
    click_button "Flag"
    assert_selector "[role=menu][aria-label=Flag]"
    click_button "Edit Flags"
    assert_selector "dialog#dlg-edit-flags[open] h2", text: "Edit Flags"
    page.send_keys :escape
    assert_no_selector "dialog[open]"
    assert_no_selector "[role=menu][aria-label=Flag]"
    assert page.evaluate_script("document.activeElement.matches('[data-menu-target=trigger]') && document.activeElement.textContent.trim() === 'Flag'"),
      "focus went to #{page.evaluate_script('document.activeElement.tagName')} instead of the Flag button"
  end

  test "DLG-04 [engineering] the register Flag menu uses shared placement and keeps its actions reachable" do
    plan = PlanLifecycle.create_plan(@user, name: "Flag menu proof")
    account = Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 10_000 })
    writer = TransactionWriter.new(plan)
    transaction = writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601, "amount" => -1200, "payee_name" => "Grocer", "cleared" => "uncleared"))
    page.driver.browser.manage.window.resize_to(1400, 1000)
    visit users_budget_account_transactions_path(plan.public_id, account.public_id)
    find("input[data-selection-target=row][value='#{transaction.public_id}']").click
    settled_click_button "Flag"
    assert_selector ".register-flag-menu [role=menu]"
    assert_equal "red", page.evaluate_script("document.activeElement.dataset.flagColor"), "opening focus skipped the first visible flag"
    menu = rect(".register-flag-menu [role=menu]")
    trigger = rect(".register-flag-menu [data-menu-target=trigger]")
    assert_operator menu["top"], :>=, 0
    assert_operator menu["bottom"], :<=, trigger["top"]
    page.send_keys :end
    assert_equal "Edit Flags", page.evaluate_script("document.activeElement.textContent.trim()")
    page.send_keys :escape
    assert_no_selector "[role=menu][aria-label=Flag]"
    assert_equal "Flag", page.evaluate_script("document.activeElement.textContent.trim()")
    assert_nil transaction.reload.flag_color

    # Select an already flagged row in this same register. Give the page
    # scroll room after the register so we can exercise the alternate
    # placement without altering the real menu or selection bar geometry.
    transaction.update!(flag_color: "blue")
    visit users_budget_account_transactions_path(plan.public_id, account.public_id)
    find("input[data-selection-target=row][value='#{transaction.public_id}']").click
    page.execute_script(<<~JS)
      document.querySelector('.register-page').style.paddingBottom = '100vh'
      const trigger = document.querySelector('.register-flag-menu [data-menu-target=trigger]')
      window.scrollBy(0, trigger.getBoundingClientRect().top - 100)
    JS
    settled_click_button "Flag"
    within(".register-flag-menu [role=menu]") do
      assert_selector "[role=menuitem][value='flag:none']", text: "Clear"
      assert_selector "[data-flag-color=blue][aria-checked=true]"
    end
    assert_equal "flag:none", page.evaluate_script("document.activeElement.value")
    menu = rect(".register-flag-menu [role=menu]")
    trigger = rect(".register-flag-menu [data-menu-target=trigger]")
    assert_operator trigger["top"], :<=, 110, "fixture did not put the trigger near the top"
    assert_operator menu["top"], :>=, trigger["bottom"], "the menu did not open below the trigger"
    assert_operator menu["bottom"], :<=, page.evaluate_script("innerHeight")
    page.send_keys :escape
    assert_no_selector "[role=menu][aria-label=Flag]"
    assert_equal "blue", transaction.reload.flag_color
  ensure
    page.driver.browser.manage.window.resize_to(*DESKTOP_WINDOW)
  end
end
