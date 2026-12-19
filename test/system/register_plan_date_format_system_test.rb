require "application_system_test_case"

class RegisterPlanDateFormatSystemTest < ApplicationSystemTestCase
  test "the register Date column follows saved Plan Settings without changing the ledger" do
    travel_to Date.new(2026, 12, 14) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Calendar format proof")
      account = Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
      writer = TransactionWriter.new(plan)
      posted = writer.persist_new!(writer.build("account_id" => account.public_id, "date" => "2026-12-14",
        "amount" => -12_000, "payee_name" => "Market", "cleared" => "uncleared"))
      scheduled = plan.scheduled_transactions.create!(account: account, date_first: Date.new(2026, 12, 20),
        date_next: Date.new(2026, 12, 20), frequency: "monthly", amount: -8_000, payee: plan.payees.create!(name: "Scheduled rent"))
      dates_and_amounts = -> { [ posted.reload.date, posted.amount, scheduled.reload.date_next, scheduled.amount, account.reload.balance ] }
      original = dates_and_amounts.call
      settings = settings_users_budget_path(plan.public_id)
      register = users_budget_account_transactions_path(plan.public_id, account.public_id)

      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path

      [ [ "DD/MM/YYYY", "14/12/2026", "20/12/2026" ], [ "YYYY-MM-DD", "2026-12-14", "2026-12-20" ],
        [ "DD/MM/YYYY", "14/12/2026", "20/12/2026" ] ].each do |format, posted_date, scheduled_date|
        visit settings
        select format, from: "Date format"
        click_button "Save settings"
        assert_text "Plan settings saved."
        assert_equal format, plan.reload.date_format
        visit register
        within("tbody tr", text: "Market") { assert_selector 'td[data-label="Date"]', exact_text: posted_date }
        within("tbody tr", text: "Scheduled rent") do
          assert_selector 'td[data-label="Date"]', exact_text: "#{scheduled_date} (scheduled, Monthly)"
          assert_selector 'input[name="expected_date"][value="2026-12-20"]', visible: :all
        end
        assert_equal original, dates_and_amounts.call
      end
      page.refresh
      within("tbody tr", text: "Market") { assert_selector 'time[datetime="2026-12-14"]', exact_text: "14/12/2026" }
      within("tbody tr", text: "Scheduled rent") { assert_selector 'time[datetime="2026-12-20"]', exact_text: "20/12/2026" }
      assert_includes find(".shell-balance-summary").text, "$88.00"
    end
  end
end
