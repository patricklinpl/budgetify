require_relative "ledger_invariants"

# Setup and helpers shared by the #415 register review tests (Approve, Reject,
# Match, Unmatch). Synthetic data only.
module RegisterReviewHelpers
  extend ActiveSupport::Concern
  include LedgerInvariants

  TURBO = { "X-Turbo-Request-Id" => "t" }.freeze
  CSV3 = "Date,Payee,Memo,Outflow,Inflow\n2026-12-10,Shop One,first,12.50,\n2026-12-11,Shop Two,second,4.25,\n2026-12-12,Employer,third,,7.00\n".freeze
  MATCH_CSV = "Date,Payee,Memo,Outflow,Inflow\n2026-12-12,AUD match,AUD match 1,3.21,\n".freeze

  included do
    setup do
      travel_to Time.zone.local(2026, 12, 15, 12)
      @user = User.create!(email_address: "review@example.com", password: "password123")
      sign_in_as(@user)
      @plan = PlanLifecycle.create_plan(@user, name: "Review plan")
      @checking = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 1_000_000 })
      @savings = Account.open!(budget: @plan, attributes: { "name" => "Savings", "type" => "savings", "balance" => 50_000 })
      @card = Account.open!(budget: @plan, attributes: { "name" => "Visa", "type" => "creditCard", "balance" => 0 })
      group = @plan.category_groups.create!(name: "Needs")
      @groceries = group.categories.create!(budget: @plan, name: "Groceries")
      @fun = group.categories.create!(budget: @plan, name: "Fun")
      @writer = TransactionWriter.new(@plan)
      @month = Date.current.beginning_of_month
      # [reference] the recordings start from a 1,000.00 starting balance that is uncleared.
      Transaction.transaction { @writer.set_cleared!(@checking.transactions.find_by!(opening_balance: true), "uncleared") }
    end
  end

  def typed(amount, memo: "typed", account: @checking, date: Date.new(2026, 12, 12), cleared: "uncleared", category: @groceries, lines: nil, extra: {})
    attrs = { "account_id" => account.public_id, "date" => date.iso8601, "amount" => amount, "category_id" => (lines ? nil : category&.public_id), "payee_name" => "Typed Payee",
      "memo" => memo, "cleared" => cleared, "subtransactions" => lines }.merge(extra).compact
    @writer.persist_new!(@writer.build(attrs))
  end

  def import!(text, account: @checking)
    file = Rack::Test::UploadedFile.new(StringIO.new(text), "text/csv", original_filename: "bank.csv")
    post users_budget_account_import_preview_path(@plan.public_id, account.public_id), params: { file: file, date_format: "iso" }, headers: TURBO
    return false if css_select("form.import-confirm").empty?

    post users_budget_account_import_confirm_path(@plan.public_id, account.public_id),
      params: { draft: css_select("form.import-confirm input[name=draft]").first["value"], digest: css_select("form.import-confirm input[name=digest]").first["value"] }, headers: TURBO
    true
  end

  def bulk(operation, rows, account: @checking, **params)
    post bulk_users_budget_account_transactions_path(@plan.public_id, account.public_id), params: { operation: operation, transaction_ids: rows.map(&:public_id) }.merge(params)
  end

  def undo_step = post(users_budget_undo_path(@plan.public_id), headers: { "X-Turbo-Request-Id" => "t#{SecureRandom.hex(3)}" })
  def redo_step = post(users_budget_redo_path(@plan.public_id), headers: { "X-Turbo-Request-Id" => "t#{SecureRandom.hex(3)}" })

  def live(account = @checking) = Transaction.uncached { @plan.transactions.not_deleted.where(account: account).order(:id).to_a }
  def hidden = Transaction.uncached { @plan.transactions.where(deleted: true).where.not(import_id: nil).order(:id).to_a }
  def steps = UndoStep.where(budget: @plan).count

  # [balance, cleared, uncleared] of the account, read again.
  def figures(account = @checking)
    account.reload
    [ account.balance, account.cleared_balance, account.uncleared_balance ]
  end

  def state
    Transaction.uncached do
      months = [ @month, @month - 1.month ]
      {
        rows: Transaction.where(budget_id: @plan.id).order(:id).map { |t| t.attributes.except("created_at", "updated_at", "knowledge") },
        lines: SubTransaction.where(transaction_id: Transaction.where(budget_id: @plan.id).select(:id)).order(:id).map { |s| s.attributes.except("created_at", "updated_at", "knowledge") },
        balances: @plan.accounts.reload.order(:id).map { |a| [ a.balance, a.cleared_balance, a.uncleared_balance ] },
        activity: months.flat_map { |m| @plan.categories.order(:id).map { |c| MonthCategory.find_by(category_id: c.id, month: m)&.activity.to_i } },
        funding: months.map { |m| CreditCardFunding.new(@plan).payment_activity(@card.id, m) },
        ready_to_assign: months.map { |m| MonthSerializer.summary_as_json(@plan, m)[:to_be_budgeted] }
      }
    end
  end

  # money: Ready to Assign plus the categories equal the money; true only when
  # every live row carries a category (an imported outflow has none).
  def assert_books(label = nil, money: false)
    assert_account_balances(@plan, label)
    assert_category_activity(@plan, label)
    assert_money_kept(@plan, label: label) if money
  end

  # One action, one step, one Undo back to the exact state before, one Redo to
  # the exact state after.
  def assert_one_step(operation, rows, account: @checking, **params)
    before = state
    count = steps
    bulk(operation, rows, account: account, **params)
    assert flash[:alert].blank?, flash[:alert]
    assert_equal count + 1, steps, "#{operation} records one step"
    assert_not_equal before, state
    assert_books(operation)
    done = state
    undo_step
    assert_equal "Undid #{{ "approve" => "approving", "reject" => "rejecting", "match" => "matching", "unmatch" => "unmatching" }.fetch(operation)} the transactions.", flash[:undo_status]
    assert_equal before, state, "Undo of #{operation}"
    assert_books("undo #{operation}")
    redo_step
    assert_equal done, state, "Redo of #{operation}"
    assert_books("redo #{operation}")
  end
end
