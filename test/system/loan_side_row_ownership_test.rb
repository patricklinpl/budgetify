require "application_system_test_case"

# #477 [engineering]: each payment's escrow stays with that payment. Synthetic data.
class LoanSideRowOwnershipTest < ApplicationSystemTestCase
  test "deleting one of two synthetic loan payments leaves the other escrow row" do
    travel_to Date.new(2026, 12, 15)
    user = users(:one)
    plan = PlanLifecycle.create_plan(user, name: "Payment ownership proof")
    group = plan.category_groups.create!(name: "House expenses")
    category = group.categories.create!(budget: plan, name: "Mortgage")
    loan = Account.open!(budget: plan, attributes: { "name" => "Mortgage", "type" => "mortgage", "balance" => -1_000_000 })
    loan.update!(interest_rate: 0, escrow: 20_000, paired_category: category)
    loan.transactions.update_all(date: Date.new(2026, 11, 15))
    cash = Account.open!(budget: plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 1_000_000 })
    first = loan.record_loan_payment!(from_account: cash, amount: 100_000, date: Date.new(2026, 12, 3), memo: "First payment", request_id: "demo-pair-ab")
    second = loan.record_loan_payment!(from_account: cash.reload, amount: 80_000, date: Date.new(2026, 12, 6), memo: "Second payment", request_id: "demo-pair-AB")
    assert_equal [ 820_000, -860_000 ], [ cash.reload.balance, loan.reload.balance ]
    assert_equal 2, loan.transactions.not_deleted.where(loan_kind: "escrow").count
    second_escrow = loan.transactions.not_deleted.where(loan_kind: "escrow", date: second.date).sole

    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    register = users_budget_account_transactions_path(plan.public_id, loan.public_id)
    visit register
    assert_text "First payment"
    assert_text "Second payment"
    assert_selector "td[data-label=Memo]", text: "Escrow held", count: 2
    capture("before")
    within("tr", text: "First payment") { settled_click_link "Edit", name: "Edit payment link" }
    assert_text "EDIT PAYMENT"
    click_button "Delete Payment"
    assert_current_path register
    assert_text "Payment deleted."
    assert_no_text "First payment"
    assert_text "Second payment"
    assert_selector "td[data-label=Memo]", text: "Escrow held", count: 1
    assert first.reload.deleted?
    assert_not second.reload.deleted?
    assert_not second_escrow.reload.deleted?
    assert_equal(-20_000, second_escrow.amount)
    assert_equal [ 920_000, -940_000 ], [ cash.reload.balance, loan.reload.balance ]
    capture("after")
  end

  private
    def capture(state)
      return unless ENV["LOAN_OWNERSHIP_PROOF"].present?

      save_screenshot File.join(ENV.fetch("LOAN_OWNERSHIP_PROOF"), "loan477-#{state}.png")
    end
end
