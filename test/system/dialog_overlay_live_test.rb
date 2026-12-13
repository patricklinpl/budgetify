require "application_system_test_case"

# #71 overlay geometry and safety, in production screens with real data (the
# preview contract is in dialog_primitives_system_test). Both screens use the
# shared primitives unchanged: no feature markup was edited for this.
#   - DLG-01 viewport fit and long content: the Fresh Start dialog, with a long
#     unbroken plan name, on a short window.
#   - DLG-07 focus restore: Edit Flags opens from a Flag menu item; when the
#     dialog closes, focus goes back to the Flag button, not to <body>.
class DialogOverlayLiveTest < ApplicationSystemTestCase
  LONG_NAME = "Household-budget-for-the-whole-family-including-every-sinking-fund-2026".freeze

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
end
