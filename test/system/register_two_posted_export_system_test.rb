require "application_system_test_case"
require "tmpdir"

class RegisterTwoPostedExportSystemTest < ApplicationSystemTestCase
  test "exporting two posted rows downloads only their CSV bytes and leaves the ledger unchanged" do
    travel_to Time.zone.local(2026, 12, 14, 23, 15) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Selected export plan")
      plan.update!(date_format: "DD/MM/YYYY")
      account = Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
      group = plan.category_groups.create!(name: "Food")
      coffee = group.categories.create!(budget: plan, name: "Dining out")
      groceries = group.categories.create!(budget: plan, name: "Groceries")
      writer = TransactionWriter.new(plan)
      cafe = writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601,
        "payee_name" => "Cafe", "amount" => -60_000, "memo" => "Selected cafe", "category_id" => coffee.public_id,
        "cleared" => "cleared", "approved" => true, "flag_color" => "red"))
      grocer = writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601,
        "payee_name" => "Grocer", "amount" => -50_000, "memo" => "Selected grocer", "category_id" => groceries.public_id,
        "cleared" => "cleared", "approved" => true))
      baseline = account.transactions.order(:id).map(&:attributes)
      knowledge = plan.reload.server_knowledge
      assert_equal(-10_000, account.reload.balance)

      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit users_budget_account_transactions_path(plan.public_id, account.public_id)
      [ cafe, grocer ].each do |row|
        find("input[name='transaction_ids[]'][value='#{row.public_id}']").click
      end

      Dir.mktmpdir("two-posted-export-") do |dir|
        browser = page.driver.browser
        browser.execute_cdp("Browser.setDownloadBehavior", behavior: "allow", downloadPath: dir)
        begin
          within(".register-selection-bar") { click_button "More", exact: true }
          within("#register-selection-more") { click_button "Export 2 Transactions", exact: true }
          within("dialog#dlg-export-selected[open]") { click_button "Export", exact: true }
          filename = "Selected Transactions for Selected export plan as of 2026-12-14 23-15.csv"
          path = File.join(dir, filename)
          page.document.synchronize(8) do
            raise Capybara::ExpectationNotMet, "Expected one two-row CSV; got #{Dir.children(dir).inspect}" unless File.file?(path)
          end
          assert_equal [ filename ], Dir.children(dir)
          contents = File.binread(path)
          actual = contents.split("\r\n", -1)
          assert_equal '"Account","Flag","Date","Payee","Category Group/Category","Category Group","Category","Memo","Outflow","Inflow","Cleared"', actual.shift
          expected = [
            '"Checking","Red","14/12/2026","Cafe","Food: Dining out","Food","Dining out","Selected cafe",$60.00,$0.00,"Cleared"',
            '"Checking","","14/12/2026","Grocer","Food: Groceries","Food","Groceries","Selected grocer",$50.00,$0.00,"Cleared"'
          ]
          assert_equal expected.sort, actual.sort
        ensure
          browser.execute_cdp("Browser.setDownloadBehavior", behavior: "default")
        end
      end

      assert_equal baseline, account.transactions.order(:id).map(&:attributes)
      assert_equal knowledge, plan.reload.server_knowledge
      assert_equal(-10_000, account.reload.balance)
    end
  end
end
