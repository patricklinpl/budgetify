require "application_system_test_case"
require "tmpdir"

# #309 register row selection in a real browser: tick rows, read the bar count,
# open the Export Transactions dialog and cancel it (no side effect).
class RegisterSelectionSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    plan = PlanLifecycle.create_plan(@user, name: "Selection plan")
    account = Account.open!(budget: plan, attributes: { "name" => "Savings", "type" => "savings", "balance" => 45_000 })
    writer = TransactionWriter.new(plan)
    %w[Alpha Beta].each_with_index do |payee, i|
      writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601, "amount" => -(i + 1) * 1000, "payee_name" => payee, "cleared" => "uncleared"))
    end
    visit users_budget_account_transactions_path(plan.public_id, account.public_id)
  end

  test "ticking rows shows the selected count and Export opens a dialog that Cancel closes" do
    assert_selector ".register-selection-bar", visible: :hidden
    find("input[aria-label='Select transaction #{Date.current.iso8601} Alpha']").click
    assert_selector "[data-selection-target=count]", exact_text: "Selected Total (1)"
    find("input[aria-label='Select transaction #{Date.current.iso8601} Beta']").click
    assert_selector "[data-selection-target=count]", exact_text: "Selected Total (2)"
    assert_no_button "Export 2 Transactions"
    trigger = find("button[aria-controls=register-selection-more]", text: "More")
    trigger.send_keys(:arrow_down)
    assert_selector "#register-selection-more [role=menuitem]:focus", exact_text: "Export 2 Transactions"
    find("#register-selection-more [role=menuitem]").send_keys(:escape)
    assert_no_selector "#register-selection-more"
    assert_selector "button[aria-controls=register-selection-more]:focus"

    click_button "More", exact: true
    find("h1", text: "Savings").click
    assert_no_selector "#register-selection-more"
    trigger.send_keys(:arrow_down)
    find("#register-selection-more [role=menuitem]").send_keys(:enter)
    assert_no_selector "#register-selection-more"
    assert_selector "dialog#dlg-export-selected[open] h2", text: "Export Transactions"
    within("dialog#dlg-export-selected") { click_button "Cancel" }
    assert_no_selector "dialog#dlg-export-selected[open]"
    assert_selector "button[aria-controls=register-selection-more]:focus"
    assert_selector "[data-selection-target=count]", exact_text: "Selected Total (2)"
  end

  test "the browser downloads one selected row with the plan name in the filename" do
    now = Time.current.change(sec: 0)
    travel_to now do
      Dir.mktmpdir("selected-register-csv-") do |dir|
        browser = page.driver.browser
        browser.execute_cdp("Browser.setDownloadBehavior", behavior: "allow", downloadPath: dir)
        begin
          before = Transaction.count
          find("input[aria-label='Select transaction #{Date.current.iso8601} Alpha']").click
          select_export("Export 1 Transaction")
          within("dialog#dlg-export-selected[open]") { click_button "Cancel", exact: true }
          assert_no_selector "dialog#dlg-export-selected[open]"
          assert_empty Dir.children(dir)
          assert_equal before, Transaction.count
          assert_selector "[data-selection-target=count]", exact_text: "Selected Total (1)"

          select_export("Export 1 Transaction")
          within("dialog#dlg-export-selected[open]") { click_button "Export", exact: true }
          file = File.join(dir, "Selected Transactions for Selection plan as of #{now.strftime('%Y-%m-%d %H-%M')}.csv")
          page.document.synchronize(8) do
            raise Capybara::ExpectationNotMet, "Expected selected transaction CSV; got #{Dir.children(dir).inspect}" unless File.file?(file)
          end
          assert_equal [ File.basename(file) ], Dir.children(dir)
          lines = File.binread(file).split("\r\n")
          assert_equal 2, lines.size
          assert_equal PlanExport::REGISTER_HEADER.map { |field| %Q("#{field}") }.join(","), lines.first
          assert_match(/\A"Savings","[^"]*","[^"]*","Alpha",/, lines.last)
          assert_equal before, Transaction.count
        ensure
          browser.execute_cdp("Browser.setDownloadBehavior", behavior: "default")
        end
      end
    end
  end

  test "bar actions in a real browser: Set Memo, Clear, Duplicate and Delete report the selected count" do
    find("input[aria-label='Select transaction #{Date.current.iso8601} Alpha']").click
    find("input[aria-label='Select transaction #{Date.current.iso8601} Beta']").click
    find("input[aria-label='Memo for selected transactions']").set("Bulk note")
    click_button "Set Memo"
    assert_text "2 transactions updated."
    assert_selector "td[data-label=Memo]", text: "Bulk note", count: 2
    find("input[aria-label='Select transaction #{Date.current.iso8601} Alpha']").click
    click_button "Clear"
    assert_text "1 transaction cleared."
    find("input[aria-label='Select transaction #{Date.current.iso8601} Beta']").click
    click_button "Duplicate"
    assert_text "1 transaction duplicated."
    assert_selector "td[data-label=Payee]", text: "Beta", count: 2
    find("input[aria-label='Select transaction #{Date.current.iso8601} Alpha']").click
    click_button "Delete"
    assert_text "1 transaction deleted."
    assert_no_selector "td[data-label=Payee]", text: "Alpha"
  end

  # #65 FLAG-01 [reference]: the Flag button opens a menu of six flags; applying one
  # sets it on the selected row; Edit Flags renames and Done shows the new name.
  test "the Flag menu applies a flag, offers Clear for a flagged row, and Edit Flags renames one" do
    find("input[aria-label='Select transaction #{Date.current.iso8601} Alpha']").click
    click_button "Flag"
    assert_selector "[role=menu][aria-label=Flag] [role^=menuitem]", count: 7
    assert_no_selector "[role^=menuitem]", text: "Clear", visible: :visible
    click_button "Edit Flags"
    assert_selector "dialog#dlg-edit-flags[open] h2", text: "Edit Flags"
    fill_in "Orange flag name", with: "Probe Flag"
    click_button "Done"
    assert_text "Flag names saved."
    find("input[aria-label='Select transaction #{Date.current.iso8601} Alpha']").click
    click_button "Flag"
    assert_selector "[role^=menuitem]", text: "Probe Flag"
    find("[role^=menuitem]", text: "Probe Flag").click
    assert_text "1 transaction flagged."
    assert_selector "svg.register-flag--orange[aria-label='Probe Flag']", count: 1
    find("input[aria-label='Select transaction #{Date.current.iso8601} Alpha']").click
    click_button "Flag"
    assert_selector "[role=menuitemradio][aria-checked=true]", text: "Probe Flag", count: 1
    assert_selector "[role=menuitemradio][aria-checked=true]", count: 1
    find("[role^=menuitem]", text: "Clear").click
    assert_text "1 transaction unflagged."
    assert_no_selector "svg.register-flag--orange"
  end
  private
    def select_export(label)
      within(".register-selection-bar") { click_button "More", exact: true }
      within("#register-selection-more") { click_button label, exact: true }
    end
end
