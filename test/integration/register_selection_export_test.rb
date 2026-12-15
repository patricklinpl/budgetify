require "test_helper"

# #309 (#62 EXPORT-01 follow-up): selected-transactions export. Synthetic data only.
class RegisterSelectionExportTest < ActionDispatch::IntegrationTest
  include ActiveSupport::Testing::TimeHelpers

  setup do
    travel_to Time.zone.local(2026, 12, 4, 10, 15)
    @user = User.create!(email_address: "sel@example.com", password: "password123")
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Sel plan")
    @checking = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    @savings = Account.open!(budget: @plan, attributes: { "name" => "Savings", "type" => "savings", "balance" => 50_000 })
    group = @plan.category_groups.create!(name: "Needs")
    @groceries = group.categories.create!(budget: @plan, name: "Groceries")
    @writer = TransactionWriter.new(@plan)
    @a = put(@checking, -10_000, "2026-12-02", "Corner Shop")
    @b = put(@checking, -2_500, "2026-12-04", "Bakery")
    @other = put(@savings, -700, "2026-12-03", "Elsewhere")
  end

  teardown { travel_back }

  def put(account, amount, date, payee)
    @writer.persist_new!(@writer.build("account_id" => account.public_id, "date" => date, "amount" => amount, "category_id" => @groceries.public_id, "payee_name" => payee, "memo" => ""))
  end

  def export(ids)
    post export_selected_users_budget_account_transactions_path(@plan.public_id, @checking.public_id), params: { transaction_ids: ids }
  end

  test "[reference] the filename uses the plan but the CSV keeps the selected account and row" do
    export([ @a.public_id ])
    assert_response :success
    assert_equal "text/csv", response.media_type
    assert_includes response.headers["Content-Disposition"], 'filename="Selected Transactions for Sel plan as of 2026-12-04 10-15.csv"'
    lines = response.body.split("\r\n")
    assert_equal 2, lines.size
    assert_equal PlanExport::REGISTER_HEADER.map { |field| %Q("#{field}") }.join(","), lines.first
    assert_match(/\A"Checking","[^"]*","[^"]*","Corner Shop",/, lines.last)
    assert_not response.body.end_with?("\n")
  end

  test "ids from another account are ignored and nothing selected reloads the register" do
    export([ @other.public_id ])
    assert_redirected_to users_budget_account_transactions_path(@plan.public_id, @checking.public_id)
    export([])
    assert_redirected_to users_budget_account_transactions_path(@plan.public_id, @checking.public_id)
  end

  test "the register has a checkbox per row and the Export Transactions dialog" do
    get users_budget_account_transactions_path(@plan.public_id, @checking.public_id)
    assert_select "input[type=checkbox][name='transaction_ids[]']", 3
    assert_select ".register-selection-bar button[aria-controls=register-selection-more][aria-haspopup=menu]", text: "More"
    assert_select "#register-selection-more[role=menu][hidden] button[role=menuitem][data-dialog-id=dlg-export-selected]", text: "Export 0 Transactions"
    assert_select "dialog#dlg-export-selected h2", "Export Transactions"
  end
end
