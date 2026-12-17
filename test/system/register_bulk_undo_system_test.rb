require "application_system_test_case"

# #416 in a real browser: select two rows, Delete, one Undo brings both back,
# one Redo deletes both again. Synthetic data only. Set BULK_UNDO_PROOF=<directory> to
# save screenshots.
class RegisterBulkUndoSystemTest < ApplicationSystemTestCase
  test "[reference] Delete two selected rows, Undo once restores both, Redo deletes both" do
    user = users(:one)
    plan = PlanLifecycle.create_plan(user, name: "Bulk undo demo")
    checking = Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    category = plan.category_groups.create!(name: "Essentials").categories.create!(budget: plan, name: "Pantry")
    writer = TransactionWriter.new(plan)
    [ [ "Grocer", 10, "cleared", "red" ], [ "Cafe", 40, "uncleared", "blue" ], [ "Market", 60, "uncleared", nil ] ].each do |payee, amount, cleared, flag|
      writer.persist_new!(writer.build({ "account_id" => checking.public_id, "date" => Date.current.iso8601, "amount" => -amount * 1000,
        "category_id" => category.public_id, "payee_name" => payee, "cleared" => cleared, "flag_color" => flag }.compact))
    end
    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path

    visit users_budget_account_transactions_path(plan.public_id, checking.public_id)
    save_screenshot(File.join(ENV["BULK_UNDO_PROOF"], "budgetify-bulk-undo-before.png")) if ENV["BULK_UNDO_PROOF"].present?
    find("input[aria-label='Select transaction #{Date.current.iso8601} Grocer']").click
    find("input[aria-label='Select transaction #{Date.current.iso8601} Cafe']").click
    click_button "Delete"
    assert_text "2 transactions deleted."
    assert_no_selector "td[data-label=Payee]", text: "Grocer"
    assert_no_selector "td[data-label=Payee]", text: "Cafe"
    assert_selector "td[data-label=Payee]", text: "Market"
    save_screenshot(File.join(ENV["BULK_UNDO_PROOF"], "budgetify-bulk-undo-deleted.png")) if ENV["BULK_UNDO_PROOF"].present?

    click_button "Undo"
    assert_text "Undid deleting the transactions."
    assert_selector "td[data-label=Payee]", text: "Grocer"
    assert_selector "td[data-label=Payee]", text: "Cafe"
    assert_equal [ [ "red", "cleared" ], [ "blue", "uncleared" ], [ nil, "uncleared" ] ],
      plan.transactions.not_deleted.where.not(opening_balance: true).order(:id).map { |t| [ t.flag_color, t.cleared ] }
    save_screenshot(File.join(ENV["BULK_UNDO_PROOF"], "budgetify-bulk-undo-restored.png")) if ENV["BULK_UNDO_PROOF"].present?

    click_button "Redo"
    assert_text "Redid deleting the transactions."
    assert_no_selector "td[data-label=Payee]", text: "Grocer"
    assert_no_selector "td[data-label=Payee]", text: "Cafe"
    assert_equal [ "Market" ], plan.transactions.not_deleted.where.not(opening_balance: true).map { |t| t.payee.name }
  end
end
