require "test_helper"

# #65 payees manager. [reference] PAYEE-03: two purchase payees combined into one
# keep both 100.00 outflows with their accounts, dates and categories; Undo
# separates them, Redo recombines them, money unchanged. [reference] PAYEE-02:
# Hide moves a payee to Hidden Payees, it is no longer suggested, its
# transaction stays; Unhide restores it. [engineering] which payee is kept, the
# rows that move, the stale refusals, validation and isolation. Synthetic data.
class PayeesCombineHideTest < ActionDispatch::IntegrationTest
  def turbo = { "X-Turbo-Request-Id" => "payees" }

  setup do
    @user = User.create!(email_address: "combine@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Combine plan")
    @cash = Account.open!(budget: @budget, attributes: { "name" => "TEST Cash", "type" => "checking", "balance" => 500_000 })
    @savings = Account.open!(budget: @budget, attributes: { "name" => "TEST Savings", "type" => "savings", "balance" => 300_000 })
    @groceries = @budget.categories.not_deleted.where(internal: false).where.not(category_group_id: nil).order(:id).first
    @alpha = @budget.payees.create!(name: "TEST Purchase Alpha")
    @beta = @budget.payees.create!(name: "TEST Purchase Beta")
    @other = @budget.payees.create!(name: "TEST Other")
    @writer = TransactionWriter.new(@budget)
    @tx_a = add(@cash, @alpha, -100_000, Date.current - 3)
    @tx_b = add(@savings, @beta, -100_000, Date.current - 1)
  end

  def add(account, payee, amount, date, extra = {})
    @writer.persist_new!(@writer.build({ "account_id" => account.public_id, "date" => date.iso8601, "amount" => amount,
      "payee_id" => payee.public_id, "category_id" => @groceries.public_id, "cleared" => "uncleared" }.merge(extra)))
  end

  def money = [ @cash.reload.balance, @savings.reload.balance, @budget.transactions.not_deleted.sum(:amount) ]
  def rows = @budget.transactions.where(id: [ @tx_a.id, @tx_b.id ]).order(:id).map { |t| t.attributes.slice("account_id", "date", "amount", "category_id", "deleted") }
  def listed(section = "Payees") = css_select("ul[aria-label='#{section}'] input[name='payee[name]']").map { |input| input["value"] }

  def combine(names, into)
    ids = names.map { |payee| payee.public_id }
    post combine_users_budget_payees_path(@budget.public_id), params: { payee_ids: ids, name: into }, headers: turbo
  end

  def open_manager = get(users_budget_payees_path(@budget.public_id))

  test "combining two payees into a new name keeps both transactions and their money" do
    open_manager
    before_money = money
    before_rows = rows
    combine([ @alpha, @beta ], "TEST Combined")
    assert_redirected_to users_budget_payees_path(@budget.public_id)
    follow_redirect!(headers: turbo)
    assert_select "p[role=status]", text: "Combined 2 payees into TEST Combined."
    assert_includes listed, "TEST Combined"
    assert_not_includes listed, "TEST Purchase Alpha"
    assert_not_includes listed, "TEST Purchase Beta"
    assert_select "li.payee-list__row", text: /2 transactions/

    # [engineering] The first selected payee by name is kept and renamed.
    assert_equal [ "TEST Combined", false ], [ @alpha.reload.name, @alpha.deleted ]
    assert @beta.reload.deleted
    assert_equal [ @alpha.id, @alpha.id ], [ @tx_a.reload.payee_id, @tx_b.reload.payee_id ]
    assert_equal before_rows, rows
    assert_equal before_money, money
  end

  test "Undo separates the payees and Redo recombines them, money unchanged" do
    open_manager
    before_money = money
    combine([ @alpha, @beta ], "TEST Combined")
    follow_redirect!(headers: turbo)
    assert_select "form[action='#{users_budget_undo_path(@budget.public_id)}'] button:not([disabled])", text: "Undo"

    post users_budget_undo_path(@budget.public_id), headers: turbo.merge("Referer" => users_budget_payees_url(@budget.public_id))
    follow_redirect!(headers: turbo)
    assert_select ".shell-undo-status", text: "Undid combining the payees."
    assert_equal [ "TEST Purchase Alpha", false ], [ @alpha.reload.name, @alpha.deleted ]
    assert_equal [ "TEST Purchase Beta", false ], [ @beta.reload.name, @beta.deleted ]
    assert_equal [ @alpha.id, @beta.id ], [ @tx_a.reload.payee_id, @tx_b.reload.payee_id ]
    assert_equal before_money, money
    assert_includes listed, "TEST Purchase Beta"

    post users_budget_redo_path(@budget.public_id), headers: turbo
    follow_redirect!(headers: turbo)
    assert_select ".shell-undo-status", text: "Redid combining the payees."
    assert_equal "TEST Combined", @alpha.reload.name
    assert @beta.reload.deleted
    assert_equal [ @alpha.id, @alpha.id ], [ @tx_a.reload.payee_id, @tx_b.reload.payee_id ]
    assert_equal before_money, money
  end

  test "an existing payee named in the field is kept, matched ignoring case" do
    open_manager
    combine([ @alpha, @beta ], "test purchase beta")
    assert_redirected_to users_budget_payees_path(@budget.public_id)
    assert @alpha.reload.deleted
    assert_equal [ "test purchase beta", false ], [ @beta.reload.name, @beta.deleted ]
    assert_equal [ @beta.id, @beta.id ], [ @tx_a.reload.payee_id, @tx_b.reload.payee_id ]
  end

  test "naming a payee that is not selected combines the selection into it" do
    open_manager
    combine([ @alpha, @beta ], "TEST Other")
    follow_redirect!(headers: turbo)
    assert_select "p[role=status]", text: "Combined 3 payees into TEST Other."
    assert @alpha.reload.deleted
    assert @beta.reload.deleted
    assert_equal [ @other.id, @other.id ], [ @tx_a.reload.payee_id, @tx_b.reload.payee_id ]
    post users_budget_undo_path(@budget.public_id), headers: turbo
    assert_equal [ @alpha.id, @beta.id ], [ @tx_a.reload.payee_id, @tx_b.reload.payee_id ]
    assert_not @other.reload.deleted
  end

  test "split lines, scheduled transactions, their split lines and payee locations move and come back" do
    split = add(@cash, @other, -30_000, Date.current, "category_id" => nil,
      "subtransactions" => [ { "amount" => -10_000, "payee_id" => @beta.public_id, "category_id" => @groceries.public_id },
                             { "amount" => -20_000, "category_id" => @groceries.public_id } ])
    sub = split.sub_transactions.find_by!(amount: -10_000)
    sched = @budget.scheduled_transactions.create!(account: @cash, payee: @beta, date_first: Date.current + 5, date_next: Date.current + 5, frequency: "monthly", amount: -5_000)
    sched_split = @budget.scheduled_transactions.create!(account: @cash, payee: @other, date_first: Date.current + 6, date_next: Date.current + 6, frequency: "never", amount: -10_000)
    ssub = sched_split.scheduled_sub_transactions.create!(amount: -10_000, payee: @beta)
    location = @beta.payee_locations.create!(latitude: "49.2827", longitude: "-123.1207")
    knowledge = @budget.reload.server_knowledge

    open_manager
    combine([ @alpha, @beta ], "TEST Purchase Alpha")
    assert_equal [ @alpha.id ] * 5, [ @tx_b.reload.payee_id, sub.reload.payee_id, sched.reload.payee_id, ssub.reload.payee_id, location.reload.payee_id ]
    # The moved rows carry the plan's newest knowledge, so a delta request
    # from any earlier server_knowledge returns them.
    newest = @budget.reload.server_knowledge
    assert_operator newest, :>, knowledge
    assert_equal [ newest ] * 6, [ @tx_b.knowledge, sub.knowledge, sched.knowledge, sched_split.reload.knowledge, split.reload.knowledge, location.knowledge ]

    post users_budget_undo_path(@budget.public_id), headers: turbo
    assert_equal [ @beta.id ] * 5, [ @tx_b.reload.payee_id, sub.reload.payee_id, sched.reload.payee_id, ssub.reload.payee_id, location.reload.payee_id ]
    newest = @budget.reload.server_knowledge
    assert_equal [ newest ] * 4, [ @tx_b.knowledge, sub.knowledge, sched.knowledge, location.knowledge ]
  end

  test "Undo refuses with nothing changed when a moved row was given another payee since" do
    open_manager
    combine([ @alpha, @beta ], "TEST Combined")
    @tx_b.reload.update!(payee: @other)
    post users_budget_undo_path(@budget.public_id), headers: turbo
    follow_redirect!(headers: turbo)
    assert_select ".shell-undo-status", text: UndoHistory::STALE
    assert @beta.reload.deleted
    assert_equal [ @alpha.id, @other.id ], [ @tx_a.reload.payee_id, @tx_b.reload.payee_id ]
  end

  test "Redo refuses when a new row points at a payee it would remove" do
    open_manager
    combine([ @alpha, @beta ], "TEST Combined")
    post users_budget_undo_path(@budget.public_id), headers: turbo
    late = add(@cash, @beta, -1_000, Date.current) # outside the Undo stack, as an API write would be
    post users_budget_redo_path(@budget.public_id), headers: turbo
    follow_redirect!(headers: turbo)
    assert_select ".shell-undo-status", text: UndoHistory::STALE
    assert_not @beta.reload.deleted
    assert_equal @beta.id, late.reload.payee_id
  end

  test "Undo refuses when a new payee took a combined payee's name" do
    open_manager
    combine([ @alpha, @beta ], "TEST Combined")
    @budget.payees.create!(name: "TEST Purchase Beta")
    post users_budget_undo_path(@budget.public_id), headers: turbo
    assert_match(/Nothing was changed: name has already been taken/, flash[:undo_status])
    assert @beta.reload.deleted
    assert_equal "TEST Combined", @alpha.reload.name
  end

  test "a reload drops the combine from the Undo history" do
    open_manager
    combine([ @alpha, @beta ], "TEST Combined")
    follow_redirect!(headers: turbo)
    assert_select "form[action='#{users_budget_undo_path(@budget.public_id)}'] button:not([disabled])", text: "Undo"
    open_manager
    assert_select "form[action='#{users_budget_undo_path(@budget.public_id)}'] button[disabled]", text: "Undo"
  end

  test "fewer than two payees, a blank name or a taken transfer name is refused with nothing written" do
    open_manager
    before = @budget.payees.order(:id).pluck(:name, :deleted)
    combine([ @alpha ], "TEST Combined")
    assert_response :unprocessable_entity
    assert_select "[role=alert]", text: PayeeCombine::TOO_FEW
    combine([ @alpha, @beta ], "   ")
    assert_response :unprocessable_entity
    assert_select "[role=alert]", text: PayeeCombine::NAME_MISSING
    assert_select "dialog#dlg-combine-payees ul li", count: 2
    assert_select "section[data-dialog-open-on-load='dlg-combine-payees']"
    combine([ @alpha, @beta ], @savings.transfer_payee.name)
    assert_response :unprocessable_entity
    assert_select "[role=alert]", text: /already been taken/
    assert_select "input[name='payee_ids[]'][checked]", count: 2
    assert_equal before, @budget.payees.order(:id).pluck(:name, :deleted)
    assert_equal [ @alpha.id, @beta.id ], [ @tx_a.reload.payee_id, @tx_b.reload.payee_id ]
    assert_not UndoStep.exists?(budget: @budget)
  end

  test "a name the payee field reads as a transfer is refused for combine and rename" do
    open_manager
    combine([ @alpha, @beta ], "to/from TEST Savings")
    assert_response :unprocessable_entity
    assert_select "[role=alert]", text: PayeeCombine::TRANSFER_NAME
    patch users_budget_payee_path(@budget.public_id, @alpha.public_id), params: { payee: { name: "To/From Somewhere" } }
    assert_response :unprocessable_entity
    assert_select "[role=alert]", text: PayeeCombine::TRANSFER_NAME
    assert_equal [ "TEST Purchase Alpha", false ], [ @alpha.reload.name, @alpha.deleted ]
    assert_not @beta.reload.deleted
  end

  test "transfer payees, deleted payees and other plans' payees cannot be combined" do
    other_user = User.create!(email_address: "other-combine@example.com", password: "password123")
    theirs = PlanLifecycle.create_plan(other_user, name: "Theirs").payees.create!(name: "Theirs Only")
    open_manager
    [ @savings.transfer_payee, theirs ].each do |payee|
      combine([ @alpha, payee ], "TEST Combined")
      assert_response :not_found
    end
    @beta.update!(deleted: true)
    combine([ @alpha, @beta ], "TEST Combined")
    assert_response :not_found
    assert_equal "TEST Purchase Alpha", @alpha.reload.name
    assert_equal "Theirs Only", theirs.reload.name
  end

  test "Hide moves a payee to Hidden Payees, keeps its transaction and Unhide restores it" do
    patch hide_users_budget_payee_path(@budget.public_id, @beta.public_id)
    assert_redirected_to users_budget_payees_path(@budget.public_id)
    follow_redirect!
    assert_select "p[role=status]", text: /TEST Purchase Beta is hidden/
    assert_not_includes listed, "TEST Purchase Beta"
    assert_equal [ "TEST Purchase Beta" ], listed("Hidden Payees")
    assert_select "ul[aria-label='Hidden Payees'] li", text: /1 transaction/
    assert_select "ul[aria-label='Hidden Payees'] button", text: "Unhide"
    assert_equal @beta.id, @tx_b.reload.payee_id
    assert_not @beta.reload.deleted

    patch unhide_users_budget_payee_path(@budget.public_id, @beta.public_id)
    follow_redirect!
    assert_select "p[role=status]", text: "TEST Purchase Beta is no longer hidden."
    assert_includes listed, "TEST Purchase Beta"
    assert_select "ul[aria-label='Hidden Payees']", count: 0
  end

  test "a hidden payee is not suggested in the transaction, split or scheduled editors" do
    @beta.update!(hidden: true)
    [ new_users_budget_account_transaction_path(@budget.public_id, @cash.public_id),
      new_users_budget_account_scheduled_transaction_path(@budget.public_id, @cash.public_id),
      edit_users_budget_account_transaction_split_path(@budget.public_id, @cash.public_id, @tx_a.public_id) ].each do |path|
      get path
      assert_response :success
      options = css_select("datalist option").map { |o| o["value"] }
      assert_includes options, "TEST Purchase Alpha", path
      assert_not_includes options, "TEST Purchase Beta", path
    end
  end

  test "typing a hidden payee's exact name uses that payee and keeps it hidden" do
    @beta.update!(hidden: true)
    post users_budget_account_transactions_path(@budget.public_id, @cash.public_id),
      params: { transaction: { date: Date.current.iso8601, payee: "test purchase beta", outflow: "1.00", memo: "hidden reuse" } }
    created = @budget.transactions.find_by!(memo: "hidden reuse")
    assert_equal @beta.id, created.payee_id
    assert @beta.reload.hidden
    assert_equal 1, @budget.payees.where("LOWER(name) = ?", "test purchase beta").count
  end

  test "hiding a transfer payee or another user's payee is a 404" do
    other_user = User.create!(email_address: "other-hide@example.com", password: "password123")
    theirs = PlanLifecycle.create_plan(other_user, name: "Theirs").payees.create!(name: "Theirs Only")
    patch hide_users_budget_payee_path(@budget.public_id, @savings.transfer_payee.public_id)
    assert_response :not_found
    patch hide_users_budget_payee_path(@budget.public_id, theirs.public_id)
    assert_response :not_found
    assert_not theirs.reload.hidden
    assert_not @savings.transfer_payee.reload.hidden
  end
end
