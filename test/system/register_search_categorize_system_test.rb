require "application_system_test_case"

# #416 in a real browser: search by amount, then Categorize the selected rows.
# Synthetic data only. Set CATEGORIZE_PROOF=1 to save screenshots.
class RegisterSearchCategorizeSystemTest < ApplicationSystemTestCase
  test "an amount search lists the matching row; Categorize cancels with Escape and applies to the selection" do
    user = users(:one)
    plan = PlanLifecycle.create_plan(user, name: "Categorize demo")
    checking = Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    needs = plan.category_groups.create!(name: "Essentials")
    groceries = needs.categories.create!(budget: plan, name: "Pantry")
    dining = needs.categories.create!(budget: plan, name: "Cafe visits")
    writer = TransactionWriter.new(plan)
    [ [ "Grocer", groceries, 10 ], [ "Cafe", dining, 40 ], [ "Market", groceries, 60 ] ].each do |payee, category, amount|
      writer.persist_new!(writer.build("account_id" => checking.public_id, "date" => Date.current.iso8601, "amount" => -amount * 1000,
        "category_id" => category.public_id, "payee_name" => payee, "cleared" => "uncleared"))
    end
    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path

    visit users_budget_account_transactions_path(plan.public_id, checking.public_id)
    save_screenshot("/downloads/budgetify-categorize-before.png") if ENV["CATEGORIZE_PROOF"] == "1"
    fill_in "q", with: "40"
    send_keys :enter
    assert_selector "td[data-label=Payee]", text: "Cafe"
    assert_no_selector "td[data-label=Payee]", text: "Grocer"
    assert_no_selector "td[data-label=Payee]", text: "Market"
    save_screenshot("/downloads/budgetify-search-amount.png") if ENV["CATEGORIZE_PROOF"] == "1"

    visit users_budget_account_transactions_path(plan.public_id, checking.public_id)
    find("input[aria-label='Select transaction #{Date.current.iso8601} Grocer']").click
    find("input[aria-label='Select transaction #{Date.current.iso8601} Cafe']").click
    click_button "Categorize"
    assert_selector "dialog#dlg-categorize-selected[open]"
    find("#register-categorize-category").find("optgroup[label='Essentials']")
    assert_equal "Inflow", all("#register-categorize-category optgroup").first[:label]
    find("#register-categorize-category").send_keys :escape
    assert_no_selector "dialog#dlg-categorize-selected[open]"
    assert_equal [ groceries.id, dining.id, groceries.id ], plan.transactions.not_deleted.where.not(opening_balance: true).order(:id).pluck(:category_id)

    click_button "Categorize"
    within("dialog#dlg-categorize-selected[open]") do
      select "Cafe visits", from: "Category"
      save_screenshot("/downloads/budgetify-categorize-dialog.png") if ENV["CATEGORIZE_PROOF"] == "1"
      click_button "Apply"
    end
    assert_text "2 transactions categorized as Cafe visits. 1 already had it."
    assert_equal [ dining.id, dining.id, groceries.id ], plan.transactions.not_deleted.where.not(opening_balance: true).order(:id).pluck(:category_id)
    save_screenshot("/downloads/budgetify-categorize-after.png") if ENV["CATEGORIZE_PROOF"] == "1"
  end
end
