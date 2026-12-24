require "application_system_test_case"

class RegisterFlagCloseSystemTest < ApplicationSystemTestCase
  test "Edit Flags dismisses without saving and returns focus to the selected row's Flag menu trigger" do
    user = users(:one)
    plan = PlanLifecycle.create_plan(user, name: "Everyday plan")
    plan.update!(flag_names: { "orange" => "Review" })
    account = Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    writer = TransactionWriter.new(plan)
    row = writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601,
      "amount" => -5_000, "payee_name" => "Market", "flag_color" => "orange"))
    original = row.reload.attributes
    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit users_budget_account_transactions_path(plan.public_id, account.public_id)
    checkbox = 'input[data-selection-target=row][aria-label$="Market"]'
    find(checkbox).click
    click_button "Flag"
    click_button "Edit Flags"
    assert_selector "#dlg-edit-flags[open]"
    assert_selector "#dlg-edit-flags input[type=text]", count: 6
    assert_selector "#dlg-edit-flags button[type=button][aria-label='Close Edit Flags']", text: "×"
    capture("after")

    # #65 [engineering] X, Escape and Cancel all discard the unsaved draft.
    before_edit = plan.reload.attributes.slice("flag_names", "updated_at")
    [ :enter, :space, :escape, :cancel, :click ].each do |action|
      assert_field "Orange flag name", with: "Review"
      assert_selector "#flag-name-red:focus"
      fill_in "Orange flag name", with: "Discard"
      case action
      when :enter, :space
        find_field("Orange flag name").send_keys([ :shift, :tab ], [ :shift, :tab ])
        assert_selector "#dlg-edit-flags button[aria-label='Close Edit Flags']:focus"
        capture("keyboard") if action == :enter
        find('#dlg-edit-flags button[aria-label="Close Edit Flags"]').send_keys(action)
      when :escape
        find_field("Orange flag name").send_keys(:escape)
      when :cancel
        within("#dlg-edit-flags") { click_button "Cancel" }
      when :click
        page.current_window.resize_to(390, 844)
        close = find('#dlg-edit-flags button[aria-label="Close Edit Flags"]')
        assert close.evaluate_script("((r) => r.left >= 0 && r.top >= 0 && r.right <= innerWidth && r.bottom <= innerHeight)(this.getBoundingClientRect())")
        capture("compact")
        close.click
      end
      assert_no_selector "#dlg-edit-flags[open]"
      assert_selector ".register-flag-menu [data-menu-target=trigger]:focus"
      assert_selector "#{checkbox}:checked"
      assert_equal before_edit, plan.reload.attributes.slice("flag_names", "updated_at")
      assert_equal original, row.reload.attributes
      capture("dismissed") if action == :enter
      click_button "Flag"
      click_button "Edit Flags"
    end

    assert_field "Orange flag name", with: "Review"
    fill_in "Red flag name", with: "Receipts"
    click_button "Done"
    assert_text "Flag names saved."
    page.refresh
    assert_selector 'svg.register-flag--orange[aria-label="Review"]'
    assert_equal({ "orange" => "Review", "red" => "Receipts" }, plan.reload.flag_names)
    assert_equal original, row.reload.attributes
    find(checkbox).click
    click_button "Flag"
    click_button "Edit Flags"
    assert_field "Red flag name", with: "Receipts"
    assert_field "Orange flag name", with: "Review"
    capture("saved")
  end

  private
    def capture(name)
      save_screenshot(File.join(ENV["CLOSE_FLAGS_PROOF"], "#{name}.png")) if ENV["CLOSE_FLAGS_PROOF"].present?
    end
end
