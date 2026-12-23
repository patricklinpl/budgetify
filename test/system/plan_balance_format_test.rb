require "application_system_test_case"

class PlanBalanceFormatTest < ApplicationSystemTestCase
  test "signed sidebar totals and register balances follow saved plan formats" do
    user = users(:one)
    plan = PlanLifecycle.create_plan(user, name: "Balance formats")
    cash = open_account(plan, "Cash", "cash", -300_000, Date.new(2026, 11, 23))
    debt = open_account(plan, "Debt", "creditCard", -9_750_000, Date.new(2026, 12, 20))

    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path

    [ true, false ].each do |after|
      date_format = after ? "YYYY-MM-DD" : "DD/MM/YYYY"
      visit settings_users_budget_path(plan.public_id)
      fill_in "cf_iso", with: "CAD"
      select date_format, from: "Date format"
      choose_value("cf_pos", (!after).to_s)
      choose_value("cf_dec", after ? "," : ".")
      choose_value("cf_group", after ? "." : ",")
      click_button "Save settings"
      assert_text "Plan settings saved."
      visit settings_users_budget_path(plan.public_id)
      page.refresh
      assert_field "cf_iso", with: "CAD"
      assert_field "cf_pos", with: (!after).to_s
      assert_field "cf_dec", with: after ? "," : "."
      assert_field "cf_group", with: after ? "." : ","
      assert_select "Date format", selected: date_format

      assert_register(plan, cash, after ? "-300,00$" : "-$300.00", after ? "2026-11-23" : "23/11/2026", after)
      assert_register(plan, debt, after ? "-9.750,00$" : "-$9,750.00", after ? "2026-12-20" : "20/12/2026", after)
      assert_equal [ -300_000, -9_750_000 ], [ cash.reload.balance, debt.reload.balance ]
      assert_equal [ -300_000, -9_750_000 ], plan.transactions.order(:date).pluck(:amount)
    end
  end

  private
    def open_account(plan, name, type, balance, date)
      travel_to date do
        Account.open!(budget: plan, attributes: { "name" => name, "type" => type, "balance" => balance })
      end
    end

    def choose_value(id, value)
      find("##{id} option[value='#{value}']", visible: :all).select_option
    end

    def assert_register(plan, account, balance, date, after)
      visit users_budget_account_transactions_path(plan.public_id, account.public_id)
      page.refresh
      assert_selector 'td[data-label="Date"]', exact_text: date
      within(".app-shell-account-group", text: account.name) do
        assert_selector "summary .money--negative", exact_text: balance
        assert_selector ".app-shell-account .money--negative", exact_text: balance
      end
      assert_equal [ balance, after ? "0,00$" : "$0.00", balance ], all(".shell-balance-summary .money", count: 3).map(&:text)
    end
end
