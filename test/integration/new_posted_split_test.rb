require "test_helper"

# #414 direct split creation, grounded in the three-way-create fixture.
class NewPostedSplitTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Direct split proof")
    @account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 1_030_000 })
    group = @plan.category_groups.create!(name: "Direct split categories")
    @categories = [ "Groceries", "Dining out", "Vacation" ].map { |name| group.categories.create!(budget: @plan, name: name) }
    @register = users_budget_account_transactions_path(@plan.public_id, @account.public_id)
    @editor = "#{@register}/new-posted-split"
    @new_path = new_users_budget_account_transaction_path(@plan.public_id, @account.public_id)
    @parent = { date: Date.current.iso8601, payee: "Synthetic Merchant", memo: "Three-way proof", category_id: "split", outflow: "30.00", inflow: "" }
    @lines = @categories.zip(%w[10.00 15.00 5.00]).map { |category, outflow| { category_id: category.public_id, outflow: outflow } }
  end

  test "Add Transaction offers to split into multiple categories before saving" do
    start = ledger
    get @new_path
    assert_response :ok
    assert_equal start, ledger
    assert_select "select#transaction_category_id option[value=split]", text: "Split (Multiple Categories)"
  end

  test "first save creates one posted parent, applies the balance once, and records one undo" do
    get @new_path
    start = ledger
    assert_equal 1_030_000, start[3]
    assert_equal [ 0, 0, 0 ], category_activity
    post @editor, params: { transaction: @parent, split_action: "start" }
    assert_response :ok
    assert_select "input[name='transaction[payee]'][value='Synthetic Merchant']"
    assert_select "input[name='transaction[memo]'][value='Three-way proof']"
    assert_select "input#split_outflow[value='30.00']"
    assert_select "fieldset.split-editor__row", count: 2
    assert_select "button", text: "Auto-Distribute", count: 0
    assert_equal start, ledger

    post @editor, params: editor_params("add_row", @lines.first(2))
    assert_response :ok
    assert_select "fieldset.split-editor__row", count: 3
    assert_select "input#split_rows_0_outflow[value='10.00']"
    assert_equal start, ledger

    post @editor, params: editor_params("save", @lines.first(2))
    assert_response :unprocessable_entity
    assert_select "[role=alert]", text: /split rows (?:do|did) not add up to the total/
    assert_select "form[data-controller~=split-distribute][data-split-distribute-save-label-value='Save']" do
      assert_select "button[type=button][hidden][data-amount-privacy-action]", text: "Auto-Distribute"
    end
    assert_equal start, ledger

    post @editor, params: editor_params("save", @lines)
    assert_redirected_to @register
    follow_redirect!
    assert_equal [ start[0] + 1, start[1] + 3, start[2] + 1, 1_000_000, start[4] + 1 ], ledger
    row = @plan.transactions.not_deleted.find_by!(memo: "Three-way proof")
    assert_equal "Synthetic Merchant", row.payee.name
    assert_nil row.category_id
    assert_equal(-30_000, row.amount)
    assert_equal @categories.map(&:id).zip([ -10_000, -15_000, -5_000 ]), row.sub_transactions.not_deleted.order(:id).pluck(:category_id, :amount)
    assert_equal [ -10_000, -15_000, -5_000 ], category_activity

    post users_budget_undo_path(@plan.public_id), headers: { "X-Turbo-Request-Id" => "split-undo" }
    assert row.reload.deleted
    assert_equal 0, row.sub_transactions.not_deleted.count
    assert_equal 1_030_000, @account.reload.balance
    assert_equal 0, UndoStep.where(budget: @plan, undone: false).count
    assert_equal [ 0, 0, 0 ], category_activity

    post users_budget_redo_path(@plan.public_id), headers: { "X-Turbo-Request-Id" => "split-redo" }
    assert_not row.reload.deleted
    assert_equal 3, row.sub_transactions.not_deleted.count
    assert_equal 1_000_000, @account.reload.balance
    assert_equal [ -10_000, -15_000, -5_000 ], category_activity
    assert_equal 1, UndoStep.where(budget: @plan, undone: false).count
  end

  test "Adjust Manually returns the new split draft without saving even if its amounts now balance" do
    start = ledger
    draft = [ @lines.first.merge(outflow: "20.00"), @lines.last ]
    post @editor, params: editor_params("save", draft)
    assert_response :unprocessable_entity
    assert_select "button[name=split_action][value=adjust]", text: "Adjust Manually"
    assert_select "button[name=split_action][value=update_total]", count: 0
    assert_equal start, ledger

    [ draft, [ draft.first, draft.last.merge(outflow: "10.00") ] ].each do |rows|
      post @editor, params: editor_params("adjust", rows)
      assert_response :ok
      assert_select "[data-new-posted-split-target=remaining]", text: "Amount remaining to assign:"
      assert_select ".split-editor__mismatch", count: 0
      assert_select "input[name='transaction[payee]'][value='Synthetic Merchant']"
      assert_select "input[name='transaction[memo]'][value='Three-way proof']"
      assert_select "input#split_outflow[value='30.00']"
      assert_select "input#split_rows_1_outflow[value=?]", rows.last.fetch(:outflow)
      assert_equal start, ledger
    end
  end

  test "future-date and out-of-plan split categories leave the register unchanged" do
    get @new_path
    start = ledger
    future = editor_params("save", @lines)
    future[:transaction][:date] = Date.tomorrow.iso8601
    post @editor, params: future
    assert_response :unprocessable_entity
    assert_includes response.body, "date cannot be in the future"
    assert_equal start, ledger

    foreign_plan = PlanLifecycle.create_plan(@user, name: "Other plan")
    category = foreign_plan.category_groups.create!(name: "Other").categories.create!(budget: foreign_plan, name: "Not in this plan")
    tampered = @lines.first.merge(category_id: category.public_id)
    post @editor, params: editor_params("save", [ tampered, *@lines.drop(1) ])
    assert_response :unprocessable_entity
    assert_includes response.body, "Choose a category from the list."
    assert_equal start, ledger
  end

  test "Cancel returns to the register without creating anything" do
    get @new_path
    start = ledger
    post @editor, params: { transaction: @parent, split_action: "start" }
    assert_response :ok
    assert_select "a[href=?]", @register, text: "Cancel"
    get @register, headers: { "X-Turbo-Request-Id" => "split-cancel" }
    assert_response :ok
    assert_equal start, ledger
    assert_equal [ 0, 0, 0 ], category_activity
  end

  test "closing the account during a draft refuses the final save" do
    get @new_path
    post @editor, params: { transaction: @parent, split_action: "start" }
    assert_response :ok
    @account.close!
    start = ledger
    assert @account.reload.closed?

    post @editor, params: editor_params("save", @lines)
    assert_redirected_to @register
    assert_match(/closed account/, flash[:alert])
    assert_equal start, ledger
    assert_equal [ 0, 0, 0 ], category_activity
  end

  private
    def category_activity
      @categories.map { |category| category.month_categories.sum(:activity) }
    end

    def ledger
      [ @plan.transactions.not_deleted.count, SubTransaction.not_deleted.where(parent_transaction: @plan.transactions).count,
        UndoStep.where(budget: @plan).count, @account.reload.balance, @plan.payees.not_deleted.count ]
    end

    def editor_params(action, lines)
      { transaction: @parent.except(:outflow, :inflow), split_action: action, split: { outflow: "30.00", rows: lines.each_with_index.to_h { |line, index| [ index.to_s, line ] } } }
    end
end
