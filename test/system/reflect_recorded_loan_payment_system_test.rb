require "application_system_test_case"

class ReflectRecordedLoanPaymentSystemTest < ApplicationSystemTestCase
  test "Spending Breakdown counts a recorded paired loan payment once, but excludes a card payment" do
    travel_to Time.zone.local(2026, 11, 30, 12) do
      user = users(:one)
      plan = PlanLifecycle.create_plan(user, name: "Spending audit")
      cash = Account.open!(budget: plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 1_000_000 })
      loan = Account.open!(budget: plan, attributes: { "name" => "Car", "type" => "autoLoan", "balance" => -10_000_000 })
      card = Account.open!(budget: plan, attributes: { "name" => "Credit Card", "type" => "creditCard", "balance" => -100_000 })
      audit = plan.category_groups.create!(name: "Audit")
      needs = plan.category_groups.create!(name: "Needs")
      loan_category = audit.categories.create!(budget: plan, name: "Loan payment")
      groceries = needs.categories.create!(budget: plan, name: "Groceries")
      loan.update!(paired_category: loan_category)
      writer = TransactionWriter.new(plan)
      [ 10_000, 10_000, 13_210 ].each_with_index do |amount, index|
        writer.persist_new!(writer.build("account_id" => cash.public_id, "date" => Date.new(2026, 11, 11 + index).iso8601,
          "amount" => -amount, "category_id" => groceries.public_id, "payee_name" => "Grocer"))
      end
      card_payment = writer.persist_new!(writer.build("account_id" => cash.public_id, "date" => "2026-11-15",
        "amount" => -40_000, "transfer_account_id" => card.public_id))
      assert_equal card, card_payment.transfer_account
      assert_equal 40_000, card_payment.transfer_transaction.amount

      visit users_sign_in_path
      fill_in "Email", with: user.email_address
      fill_in "Password", with: "password"
      click_button "Log in"
      assert_no_current_path users_sign_in_path
      visit edit_users_budget_account_path(plan.public_id, loan.public_id)
      within("#loan-payment") do
        fill_in "Amount", with: "300"
        select "Cash", from: "From account"
      end
      settled_click_button_until "Record payment"
      assert_text "Payment recorded from Cash."
      payment = cash.transactions.not_deleted.where(transfer_account: loan).sole
      assert_equal(-300_000, payment.amount)
      assert_equal loan_category, payment.category
      assert_equal 300_000, payment.transfer_transaction.amount
      assert_nil payment.transfer_transaction.category
      knowledge_after_payment = plan.reload.server_knowledge

      visit users_budget_reflect_path(plan.public_id)
      assert_selector "#reflect-total", exact_text: "$333.21"
      assert_selector "#reflect-monthly", exact_text: "$333.21"
      assert_selector "#reflect-daily", exact_text: "$11.11"
      within('ul[aria-label="Chart legend"]') do
        assert_selector "li", count: 2
        assert_selector "li", exact_text: "Loan payment: $300.00 (90.0%)"
        assert_selector "li", exact_text: "Groceries: $33.21 (10.0%)"
      end
      within('table[aria-label="Spending by category"]') { click_link "Loan payment", exact: true }
      within('table[aria-label="Transactions for Loan payment"]') do
        assert_selector "tbody tr", count: 1
        assert_selector "td[data-label=Account]", exact_text: "Cash"
        assert_selector "td[data-label=Payee]", exact_text: "Payment: Car"
        assert_selector "td[data-label=Amount]", exact_text: "$300.00"
      end
      within('table[aria-label="Spending by category"]') { click_link "Groceries", exact: true }
      within('table[aria-label="Transactions for Groceries"]') do
        assert_selector "tbody tr", count: 3
        assert_selector "td[data-label=Payee]", exact_text: "Grocer", count: 3
      end
      assert_equal knowledge_after_payment, plan.reload.server_knowledge
    end
  end
end
