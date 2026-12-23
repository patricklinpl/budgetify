require "application_system_test_case"

class KeyboardShortcutsHelpTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Keyboard help proof")
    @account = Account.open!(budget: @plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 50_000 })
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  test "help is a read-only modal with explicit close, Escape and focus return on plan and register" do
    [ users_budget_path(@plan.public_id), users_budget_path(@plan.public_id, account: @account.public_id) ].each do |path|
      visit path
      assert_selector "[data-dialog-ready=true] > button[aria-controls=keyboard-shortcuts]"
      click_button "Keyboard Shortcuts"
      assert_selector "#keyboard-shortcuts:modal[aria-labelledby=keyboard-shortcuts-title]"
      within("#keyboard-shortcuts") do
        assert_text "Undo, when available"
        assert_text "Editing an assigned amount"
        assert_selector "kbd", text: "Escape"
        assert_selector "button:focus", text: "Close"
        find_button("Close").send_keys(:tab)
        assert_selector "button:focus", text: "Close"
        find_button("Close").send_keys(:escape)
      end
      assert_no_selector "#keyboard-shortcuts[open]"
      assert_selector "button[aria-controls=keyboard-shortcuts]:focus"
      click_button "Keyboard Shortcuts"
      within("#keyboard-shortcuts") { click_button "Close" }
      assert_no_selector "#keyboard-shortcuts[open]"
      assert_selector "button[aria-controls=keyboard-shortcuts]:focus"
      assert_current_path path
    end
    assert_equal 0, @plan.money_movements.count
  end

  test "help explains the register Flag menu's numbered options and conditional Clear" do
    writer = TransactionWriter.new(@plan)
    flagged = writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601,
      "payee_name" => "Market", "amount" => -10_000, "cleared" => "uncleared", "approved" => true))
    flagged.update!(flag_color: "red")
    plain = writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601,
      "payee_name" => "Bakery", "amount" => -5_000, "cleared" => "uncleared", "approved" => true))
    before = [ flagged.attributes, plain.attributes, @account.reload.balance, @plan.reload.knowledge ]
    visit users_budget_account_transactions_path(@plan.public_id, @account.public_id)
    click_button "Keyboard Shortcuts"
    within("#keyboard-shortcuts") do
      save_screenshot("flag-help-dialog.png")
      assert_selector "h3", text: "Register Flag menu"
      assert_text "Select transactions in the register, then open Flag."
      assert_text "Apply the flag next to that number"
      assert_selector "kbd", exact_text: "1"
      assert_selector "kbd", exact_text: "6"
      assert_text "Clear flags when Clear is available"
      assert_selector "kbd", exact_text: "0"
      click_button "Close"
    end
    assert_selector "button[aria-controls=keyboard-shortcuts]:focus"
    unflagged_checkbox = find("input[name='transaction_ids[]'][value='#{plain.public_id}']")
    unflagged_checkbox.click
    click_button "Flag"
    within("[role=menu][aria-label=Flag]") do
      assert_equal (1..6).map(&:to_s), all("[role=menuitemradio]").map { |option| option["aria-keyshortcuts"] }
      assert_no_selector "[aria-keyshortcuts='0']"
      find(":focus").send_keys(:escape)
    end
    unflagged_checkbox.click
    find("input[name='transaction_ids[]'][value='#{flagged.public_id}']").click
    click_button "Flag"
    within("[role=menu][aria-label=Flag]") do
      assert_selector "[aria-keyshortcuts='0']", text: "Clear"
      save_screenshot("flag-help-live-menu.png")
      find(":focus").send_keys(:escape)
    end
    assert_equal before, [ flagged.reload.attributes, plain.reload.attributes, @account.reload.balance, @plan.reload.knowledge ]
  end

  test "the collapsed rail keeps a named trigger and the dialog stays inside a phone viewport" do
    page.driver.browser.manage.window.resize_to(390, 700)
    visit users_budget_path(@plan.public_id)
    assert_selector "[data-dialog-ready=true] > button[aria-controls=keyboard-shortcuts]"
    assert_operator find_button("Keyboard Shortcuts").native.rect.height, :>=, 44
    click_button "Keyboard Shortcuts"
    d = find("#keyboard-shortcuts[open]")
    assert page.evaluate_script(<<~JS, d)
      (() => { const b = arguments[0].getBoundingClientRect(); return b.left >= 0 && b.right <= innerWidth && b.top >= 0 && b.bottom <= innerHeight; })()
    JS
    assert_selector "#keyboard-shortcuts button", text: "Close"
    save_screenshot("flag-help-narrow.png")
  end
end
