require "test_helper"

# #66 LOAN-08 correction/delete slice: editing or deleting a loan payment from
# the SOURCE register (where the capture was made) must move the loan by the
# payment amount, leave the interest and escrow lines alone, reverse the
# paired category, and ask before touching a reconciled transfer.
# [reference] = observed in YNAB 2026-12-01/02; [engineering] = our choice.
class LoanPaymentCorrectionTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = @user.budgets.create!(name: "Household")
    @base = "/users/budgets/#{@plan.public_id}"
    group = @plan.category_groups.create!(name: "Wants")
    @cat = group.categories.create!(budget: @plan, name: "Car Cat")
    @loan = Account.open!(budget: @plan, attributes: { "name" => "Car", "type" => "autoLoan", "balance" => -10_000_000 })
    @loan.update!(interest_rate: 6, minimum_payment: 300_000, paired_category: @cat)
    @cash = Account.open!(budget: @plan, attributes: { "name" => "Cash", "type" => "cash", "balance" => 1_000_000 })
    @loan.transactions.update_all(date: Date.current.beginning_of_month - 2.months)
    @month = Date.current
    @prev = Date.current.prev_month
  end

  teardown { Rails.cache.clear }

  def pay(amount, date, memo)
    @loan.record_loan_payment!(from_account: @cash, amount: amount, date: date, memo: memo, request_id: "rid-#{memo}")
    @loan.transactions.find_by!(memo: memo).transfer_transaction
  end

  def source_path(source) = "#{@base}/accounts/#{@cash.public_id}/transactions/#{source.public_id}"

  def edit_params(source, amount, extra = {})
    { transaction: { date: source.date.iso8601, payee: "To/From Car",
      memo: source.memo.to_s, outflow: amount, inflow: "" } }.merge(extra)
  end

  def live_side_rows = @loan.transactions.not_deleted.where(loan_kind: Account::LOAN_PAYMENT_SIDE_KINDS)

  # [engineering] a payment below interest plus escrow holds interest first, then escrow with
  # what is left, and nothing reaches principal.
  test "a payment below interest plus escrow holds interest first, then the remainder as escrow [engineering]" do
    @loan.update!(escrow: 50_000)
    source = pay(80_000, @month, "small")
    rows = live_side_rows.order(:loan_kind).to_a
    assert_equal [ [ "escrow", -30_000 ], [ "interest_estimated", -50_000 ] ], rows.map { |r| [ r.loan_kind, r.amount ] }
    assert_equal(-10_000_000, @loan.reload.balance)
    patch source_path(source), params: edit_params(source, "40")
    assert_equal [ [ "interest_estimated", -40_000 ] ], live_side_rows.map { |r| [ r.loan_kind, r.amount ] }
    assert_equal(-10_000_000, @loan.reload.balance)
  end

  # A prior month whose actual interest is recorded: the payment has no side rows.
  def recorded_month_payment(amount)
    @loan.record_loan_activity!(kind: "interest", amount: 50_000, date: @prev, memo: "Nov interest")
    pay(amount, @prev, "recorded")
  end

  test "deleting a current-month payment from the source register removes its estimated rows too [reference]" do
    source = pay(400_000, @month, "cur")
    assert live_side_rows.any?
    delete source_path(source)
    assert_equal(-10_000_000, @loan.reload.balance)
    assert_equal 0, live_side_rows.count
    assert_equal 1_000_000, @cash.reload.balance
    assert_equal 0, @cat.reload.month_categories.sum(:activity)
  end

  test "editing a current-month payment from the source register moves the loan by the delta, side rows untouched [reference]" do
    source = pay(400_000, @month, "cur")
    before_rows = live_side_rows.order(:id).pluck(:id, :amount)
    before = @loan.reload.balance
    patch source_path(source), params: edit_params(source, "450")
    assert_equal before + 50_000, @loan.reload.balance
    assert_equal before_rows.map(&:last), live_side_rows.order(:id).pluck(:amount)
    assert_equal(-450_000, @cat.reload.month_categories.sum(:activity))
  end

  test "an edit on a recorded-interest month moves the loan by the delta and leaves the interest line [reference]" do
    source = recorded_month_payment(300_000)
    before = @loan.reload.balance
    interest = @loan.transactions.not_deleted.find_by(loan_kind: "interest").amount
    patch source_path(source), params: edit_params(source, "350")
    assert_equal before + 50_000, @loan.reload.balance
    assert_equal interest, @loan.transactions.not_deleted.find_by(loan_kind: "interest").amount
  end

  test "deleting a recorded-interest-month payment adds the full amount back, interest line untouched [reference]" do
    source = recorded_month_payment(300_000)
    before = @loan.reload.balance
    delete source_path(source)
    assert_equal before - 300_000, @loan.reload.balance
    assert_equal(-50_000, @loan.transactions.not_deleted.find_by(loan_kind: "interest").amount)
    assert_equal 1_000_000, @cash.reload.balance
    assert_equal 0, @cat.reload.month_categories.sum(:activity)
  end

  test "a reconciled transfer edit asks first with the transfer wording and writes nothing [reference]" do
    source = recorded_month_payment(300_000)
    source.update!(cleared: "reconciled")
    source.transfer_transaction.update!(cleared: "reconciled")
    before = @loan.reload.balance
    patch source_path(source), params: edit_params(source, "350")
    assert_response :unprocessable_entity
    assert_select "h2", text: "Save Changes to Reconciled Transfer"
    assert_select "p", text: "This transfer has already been reconciled in Car."
    assert_select "p", text: "Any changes to this transaction will automatically modify the matching, reconciled transaction in Car and may bring the reconciliation out of balance."
    assert_equal before, @loan.reload.balance
    patch source_path(source), params: edit_params(source, "350", confirm_reconciled: "1")
    assert_equal before + 50_000, @loan.reload.balance
    assert_equal "reconciled", source.reload.cleared
    assert_equal "reconciled", source.transfer_transaction.reload.cleared
  end

  test "a reconciled transfer delete asks first with the transfer wording, then deletes both sides [reference]" do
    source = recorded_month_payment(300_000)
    source.update!(cleared: "reconciled")
    source.transfer_transaction.update!(cleared: "reconciled")
    before = @loan.reload.balance
    delete source_path(source)
    assert_response :unprocessable_entity
    assert_select "h1", text: "Delete Reconciled Transfer?"
    assert_select "p", text: "Deleting a transfer transaction will delete the transfer in both accounts."
    assert_select "p", text: "Some matching transfers in other accounts have been reconciled. Deleting these transactions could bring those account's reconciliations out of balance."
    assert_equal before, @loan.reload.balance
    delete source_path(source), params: { confirm_reconciled: "1" }
    assert_equal before - 300_000, @loan.reload.balance
    assert source.reload.deleted?
  end

  # [engineering] a re-derive that changes values: the estimated lines follow
  # the new amount and the new month, not the old ones.
  test "an edit below the month's interest re-derives the estimated lines from the smaller amount [engineering]" do
    source = pay(400_000, @month, "cur")
    interest_before = live_side_rows.find_by(loan_kind: "interest_estimated").amount
    assert_operator interest_before, :<, -40_000
    patch source_path(source), params: edit_params(source, "40")
    rows = live_side_rows.to_a
    assert_equal [ "interest_estimated" ], rows.map(&:loan_kind)
    assert_equal(-40_000, rows.first.amount)
  end

  test "an edit that moves the payment to the previous month moves the estimated lines with it [engineering]" do
    source = pay(400_000, @month, "cur")
    assert_equal [ @month ], live_side_rows.map(&:date).uniq
    patch source_path(source), params: edit_params(source, "400").tap { |p| p[:transaction][:date] = @prev.iso8601 }
    assert_equal [ @prev ], live_side_rows.reload.map(&:date).uniq
    assert_equal 1, live_side_rows.count
  end

  test "moving a payment to another loan drops the old loan's lines and derives the new loan's [engineering]" do
    other = Account.open!(budget: @plan, attributes: { "name" => "Boat", "type" => "autoLoan", "balance" => -5_000_000 })
    cat2 = @plan.category_groups.first.categories.create!(budget: @plan, name: "Boat Cat")
    other.update!(interest_rate: 6, minimum_payment: 100_000, paired_category: cat2)
    other.transactions.update_all(date: Date.current.beginning_of_month - 2.months)
    source = pay(400_000, @month, "cur")
    assert_equal 1, live_side_rows.count
    patch source_path(source), params: edit_params(source, "400").tap { |p| p[:transaction][:payee] = "To/From Boat" }
    assert_equal 0, live_side_rows.count
    assert_equal(-10_000_000, @loan.reload.balance)
    other_rows = other.transactions.not_deleted.where(loan_kind: Account::LOAN_PAYMENT_SIDE_KINDS)
    assert_equal [ "interest_estimated" ], other_rows.pluck(:loan_kind)
    assert_equal(-25_000, other_rows.first.amount)
    assert_equal(-5_000_000 + 400_000 - 25_000, other.reload.balance)
    assert_equal(-400_000, cat2.reload.month_categories.sum(:activity))
  end
end
