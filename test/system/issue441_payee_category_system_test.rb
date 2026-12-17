require "application_system_test_case"
require_relative "../test_helpers/stale_node_read"

# #441 The Category field reads transfer payee text as the server does, so it
# is off whenever the save will be a transfer. [engineering]
class Issue441PayeeCategorySystemTest < ApplicationSystemTestCase
  include StaleNodeRead

  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Payee text plan")
    @checking = open_account("Checking", "checking", 2_000_000)
    @savings = open_account("Savings", "savings", 2_000_000)
    @loan = open_account("Auto Loan", "autoLoan", -500_000, "interest_rate" => 5)
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  def open_account(name, type, balance, extra = {})
    Account.open!(budget: @plan, attributes: { "name" => name, "type" => type, "balance" => balance }.merge(extra))
  end

  def type_payee(id, text)
    find_field(id).fill_in(with: text)
  end

  def assert_category_off(id)
    settle_read { assert_field id, disabled: true }
  end

  def assert_category_on(id)
    settle_read { assert_field id, disabled: false }
  end

  def check_typed(payee, category, texts)
    texts.each do |text|
      type_payee payee, text
      assert_category_off category
      type_payee payee, ""
      assert_category_on category
    end
    type_payee payee, "To/FromNowhere"
    assert_category_on category
  end

  LOAN_TEXTS = [ "Payment:Auto Loan", "Payment:  Auto Loan", "payment: auto loan", "To/FromAuto Loan" ].freeze
  TRANSFER_TEXTS = [ "To/FromSavings", "To/From  Savings", "to/from savings" ].freeze

  test "the register turns Category off for a prefix with no space or two spaces" do
    visit new_users_budget_account_transaction_path(@plan.public_id, @checking.public_id)
    check_typed "transaction_payee", "transaction_category_id", LOAN_TEXTS
    check_typed "transaction_payee", "transaction_category_id", TRANSFER_TEXTS
  end

  test "the schedule editor turns Category off for a prefix with no space or two spaces" do
    visit new_users_budget_account_scheduled_transaction_path(@plan.public_id, @checking.public_id)
    check_typed "scheduled_transaction_payee", "scheduled_transaction_category_id", LOAN_TEXTS
    check_typed "scheduled_transaction_payee", "scheduled_transaction_category_id", TRANSFER_TEXTS
  end

  test "the split editor turns Category off for a prefix with no space or two spaces" do
    visit edit_users_budget_account_transaction_split_path(@plan.public_id, @checking.public_id, ordinary_row.public_id)
    check_typed "split_rows_0_payee", "split_rows_0_category_id", TRANSFER_TEXTS
    type_payee "split_rows_0_payee", "Payment:Savings"
    assert_category_on "split_rows_0_category_id"
  end

  test "the register keeps Category off for a loan whose stored name ends in a non-breaking space" do
    row = loan_payment
    @loan.update_columns(name: "Auto Loan ")
    visit edit_users_budget_account_transaction_path(@plan.public_id, @checking.public_id, row.public_id)
    assert_stays_off "transaction_payee", "transaction_category_id"
  end

  test "the schedule editor keeps Category off for a loan whose stored name ends in a non-breaking space" do
    row = @plan.scheduled_transactions.create!(account: @checking, amount: -50_000, frequency: "monthly",
      date_first: Date.current + 40, date_next: Date.current + 40, transfer_account: @loan, payee: @loan.transfer_payee)
    @loan.update_columns(name: "Auto Loan ")
    visit edit_users_budget_account_scheduled_transaction_path(@plan.public_id, @checking.public_id, row.public_id)
    assert_stays_off "scheduled_transaction_payee", "scheduled_transaction_category_id"
  end

  # A split line cannot pay a loan, so its row of the table is a savings account.
  test "the split editor keeps Category off for an account whose stored name ends in a non-breaking space" do
    row = ordinary_row
    row.sub_transactions.create!(amount: -30_000, payee: @savings.transfer_payee, transfer_account: @savings)
    @savings.update_columns(name: "Savings ")
    visit edit_users_budget_account_transaction_split_path(@plan.public_id, @checking.public_id, row.public_id)
    assert_stays_off "split_rows_0_payee", "split_rows_0_category_id"
  end

  test "an ordinary split payee that reads as a transfer keeps Category on" do
    row = ordinary_row
    row.sub_transactions.create!(amount: -30_000, payee: @plan.payees.create!(name: "To/FromSavings"))
    visit edit_users_budget_account_transaction_split_path(@plan.public_id, @checking.public_id, row.public_id)
    assert_selector "[data-controller~=field][data-field-ready=true]", minimum: 4
    assert_category_on "split_rows_0_category_id"
    type_payee "split_rows_0_payee", "To/From Savings"
    assert_category_off "split_rows_0_category_id"
  end

  test "a card and a loan that share a name each show their own Category text" do
    card = open_account("Card", "creditCard", 0)
    [ card, @loan ].each { |account| account.update_column(:name, "Car") }
    paired = @loan.reload.paired_category
    loan_text = paired ? "#{paired.category_group.name}: #{paired.name}" : "Category not needed"
    card_text = "Credit Card Payments: Car"
    assert_not_equal card_text, loan_text

    writer = TransactionWriter.new(@plan)
    to_card, to_loan = [ card.reload, @loan ].map do |target|
      writer.persist_new!(writer.build("date" => Date.current.iso8601, "amount" => -50_000,
        "account_id" => @checking.public_id, "payee_id" => target.transfer_payee.public_id))
    end

    visit edit_users_budget_account_transaction_path(@plan.public_id, @checking.public_id, to_loan.public_id)
    assert_stays_off "transaction_payee", "transaction_category_id"
    assert_category_text loan_text

    visit edit_users_budget_account_transaction_path(@plan.public_id, @checking.public_id, to_card.public_id)
    assert_stays_off "transaction_payee", "transaction_category_id"
    assert_category_text card_text
    type_payee "transaction_payee", "Payment: Car"
    assert_category_text loan_text
    type_payee "transaction_payee", "To/From Car"
    assert_category_text card_text
  end

  private
    def assert_category_text(text)
      settle_read { assert_selector "#transaction_category_id option[data-transfer-payee-target=replacement]", exact_text: text, visible: :all }
    end

    def ordinary_row
      writer = TransactionWriter.new(@plan)
      writer.persist_new!(writer.build("date" => Date.current.iso8601, "amount" => -30_000, "account_id" => @checking.public_id))
    end

    def loan_payment
      writer = TransactionWriter.new(@plan)
      writer.persist_new!(writer.build("date" => Date.current.iso8601, "amount" => -50_000, "account_id" => @checking.public_id,
        "payee_id" => @loan.transfer_payee.public_id))
    end

    # Clearing the field proves the script runs. The stored text, put back,
    # is then read by the script and not only rendered by the server.
    def assert_stays_off(payee, category)
      assert_category_off category
      stored = find_field(payee).value
      type_payee payee, ""
      assert_category_on category
      page.execute_script("const field = document.getElementById(arguments[0]); field.value = arguments[1]; field.dispatchEvent(new Event('input', { bubbles: true }))", payee, stored)
      assert_category_off category
    end
end
