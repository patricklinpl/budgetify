require "test_helper"

# #497 [spec]: TransactionSummaryBase.deleted and the five list operations in
# test/fixtures/files/ynab_open_api_spec_v1.88.0.yaml. Synthetic data only.
class PostedTransactionDeltaTest < ActionDispatch::IntegrationTest
  setup do
    Rails.cache.clear
    @user = User.create!(email_address: "transaction-delta@example.com", password: "password123")
    @token = @user.sessions.create!.generate_api_token!
    @plan = @user.budgets.create!(name: "Transaction delta")
    @account = @plan.accounts.create!(name: "Checking", type: "checking")
    group = @plan.category_groups.create!(name: "Food")
    @category = group.categories.create!(budget: @plan, name: "Groceries")
    @payee = @plan.payees.create!(name: "Corner Store")
    @month = Date.current.beginning_of_month
    @root = "/v1/plans/#{@plan.public_id}"
    @paths = [ "transactions", "accounts/#{@account.public_id}/transactions",
      "categories/#{@category.public_id}/transactions", "payees/#{@payee.public_id}/transactions",
      "months/#{@month.iso8601}/transactions" ].map { |path| "#{@root}/#{path}" }
  end

  teardown { Rails.cache.clear }

  test "each posted transaction list returns a deleted row only from a cursor before deletion" do
    kept = create_row!(amount: -1000)
    removed = create_row!(amount: -2000)
    cursor = list(@paths.first).fetch("server_knowledge")
    @paths.each do |path|
      assert_equal [ [ kept, false ], [ removed, false ] ].sort, rows(list(path)).sort, path
    end

    delete "#{@paths.first}/#{removed}", headers: auth
    assert_response :ok
    removed_data = response.parsed_body.fetch("data")
    assert_equal true, removed_data.dig("transaction", "deleted")
    newest = removed_data.fetch("server_knowledge")
    assert_operator newest, :>, cursor

    @paths.each_with_index do |path, index|
      assert_equal [ [ kept, false ] ], rows(list(path)), path
      delta = list(path, last_knowledge_of_server: cursor)
      assert_equal newest, delta.fetch("server_knowledge"), path
      assert_equal [ [ removed, true ] ], rows(delta), path
      assert_equal "transaction", delta.dig("transactions", 0, "type") unless index.zero?
      assert_empty rows(list(path, last_knowledge_of_server: newest)), path
      assert_equal [ [ kept, false ], [ removed, true ] ].sort,
        rows(list(path, last_knowledge_of_server: 0)).sort, path
    end

    get "#{@paths.first}/#{removed}", headers: auth
    assert_response :not_found
    assert_equal "404.2", response.parsed_body.dig("error", "id")
  end

  test "scopes, date and approval filters still apply to a deletion delta" do
    other = @plan.accounts.create!(name: "Other checking", type: "checking")
    removed = create_row!(amount: -1000, account: other, approved: false)
    cursor = list(@paths.first).fetch("server_knowledge")
    delete "#{@paths.first}/#{removed}", headers: auth
    assert_response :ok
    assert_empty rows(list(@paths[1], last_knowledge_of_server: cursor))
    assert_empty rows(list(@paths.first, last_knowledge_of_server: cursor, since_date: (@month + 1.day).iso8601))
    assert_empty rows(list(@paths.first, last_knowledge_of_server: cursor, type: "uncategorized"))
    assert_equal [ [ removed, true ] ], rows(list(@paths.first, last_knowledge_of_server: cursor, type: "unapproved"))
  end

  test "deleting a split removes its children from plain lists and sends their original IDs in deltas" do
    parent, children = create_split!
    cursor = list(@paths.first).fetch("server_knowledge")

    sign_in_as(@user)
    get users_budget_account_transactions_path(@plan.public_id, @account.public_id)
    delete users_budget_account_transaction_path(@plan.public_id, @account.public_id, parent), headers: { "X-Turbo-Request-Id" => "delete-split" }
    assert_response :redirect
    assert_equal [ false ], UndoStep.where(budget: @plan).pluck(:undone)
    newest = @plan.reload.server_knowledge
    assert_operator newest, :>, cursor
    assert_equal [ false, false ], SubTransaction.where(public_id: children).pluck(:deleted), "Delete should not change persisted lines"

    assert_empty rows(list(@paths.first))
    detail = list(@paths.first, last_knowledge_of_server: cursor).fetch("transactions").sole
    assert_equal [ parent, true ], detail.values_at("id", "deleted")
    assert_equal children.sort, detail.fetch("subtransactions").map { |row| row.fetch("id") }.sort
    assert detail.fetch("subtransactions").all? { |row| row.fetch("deleted") }

    @paths.drop(1).each_with_index do |path, i|
      expected = i == 0 || i == 3 ? children : [ children.first ]
      assert_empty rows(list(path)), path
      delta = list(path, last_knowledge_of_server: cursor).fetch("transactions")
      deleted_children = delta.select { |row| row.fetch("type") == "subtransaction" }
      assert_equal expected.sort, deleted_children.map { |row| row.fetch("id") }.sort, path
      assert deleted_children.all? { |row| row.fetch("deleted") && row.fetch("parent_transaction_id") == parent }
      assert_empty rows(list(path, last_knowledge_of_server: newest)), path
    end

    post users_budget_undo_path(@plan.public_id), headers: { "X-Turbo-Request-Id" => "undo-split" }
    assert_equal "Undid deleting the transaction.", flash[:undo_status]
    restored = list(@paths[2], last_knowledge_of_server: newest).fetch("transactions").sole
    assert_equal [ children.first, false, parent ], restored.values_at("id", "deleted", "parent_transaction_id")
  end

  test "scoped split-child filters select the same IDs on a live read, Delete delta and Undo delta" do
    parent, children = create_split!(approved: false)
    approved_parent, approved_children = create_split!(approved: true)
    exact_date = { since_date: @month.iso8601, until_date: @month.iso8601 }
    after_date = { since_date: (@month + 1.day).iso8601 }
    before_date = { until_date: (@month - 1.day).iso8601 }
    cases = [
      [ @paths[1], after_date, [] ],
      [ @paths[1], before_date, [] ],
      [ @paths[1], exact_date, children + approved_children ],
      [ @paths[1], { type: "unapproved" }, children ],
      [ @paths[1], { type: "uncategorized" }, [ children.last, approved_children.last ] ],
      [ @paths[2], { type: "uncategorized" }, [] ],
      [ @paths[2], { type: "unapproved" }, [ children.first ] ],
      [ @paths[3], { type: "unapproved" }, [ children.first ] ],
      [ @paths[4], exact_date, children + approved_children ]
    ]
    cursors = cases.map do |path, filters, current|
      snapshot = list(path, **filters)
      assert_equal current.sort, child_ids(snapshot, deleted: false), "live #{path} #{filters}"
      snapshot.fetch("server_knowledge")
    end

    sign_in_as(@user)
    get users_budget_account_transactions_path(@plan.public_id, @account.public_id)
    [ parent, approved_parent ].each do |id|
      delete users_budget_account_transaction_path(@plan.public_id, @account.public_id, id), headers: { "X-Turbo-Request-Id" => "delete-#{id}" }
      assert_response :redirect
    end
    deleted_cursors = cases.zip(cursors).map do |(path, filters, changed), cursor|
      delta = list(path, **filters, last_knowledge_of_server: cursor)
      deleted_at = delta.fetch("server_knowledge")
      assert_operator deleted_at, :>, cursor
      assert_equal changed.sort, child_ids(delta, deleted: true), "removed #{path} #{filters}"
      assert_empty child_ids(list(path, **filters), deleted: false), "plain removed #{path} #{filters}"
      assert_empty child_ids(list(path, **filters, last_knowledge_of_server: deleted_at), deleted: true), "equal cursor #{path} #{filters}"
      deleted_at
    end

    2.times do
      post users_budget_undo_path(@plan.public_id), headers: { "X-Turbo-Request-Id" => "undo-#{SecureRandom.hex(3)}" }
      assert_equal "Undid deleting the transaction.", flash[:undo_status]
    end
    cases.zip(deleted_cursors).each do |(path, filters, changed), deleted_at|
      delta = list(path, **filters, last_knowledge_of_server: deleted_at)
      assert_equal changed.sort, child_ids(delta, deleted: false), "restored #{path} #{filters}"
    end
  end

  test "split edit, Undo and Redo report replaced child IDs only to waiting delta clients" do
    parent, original = create_split!
    other = @category.category_group.categories.create!(budget: @plan, name: "Dining")
    other_payee = @plan.payees.create!(name: "Second Store")
    cursors = @paths.to_h { |path| [ path, list(path).fetch("server_knowledge") ] }
    balance = @account.reload.balance

    sign_in_as(@user)
    patch users_budget_account_transaction_split_path(@plan.public_id, @account.public_id, parent),
      params: { split_action: "save", split: { outflow: "3.00", rows: {
        "0" => { outflow: "1.50", category_id: other.public_id, payee: other_payee.name },
        "1" => { outflow: "1.50" }
      } } }
    assert_redirected_to users_budget_account_transactions_path(@plan.public_id, @account.public_id)
    saved = list(@paths.first)
    active = children_from(saved, @paths.first).map { |row| row.fetch("id") }
    assert_equal 2, active.size
    assert_empty original & active
    assert_operator saved.fetch("server_knowledge"), :>, cursors.fetch(@paths.first)
    assert_equal balance, @account.reload.balance
    assert_equal [ 0, -1500 ], [ posted_activity(@category), posted_activity(other) ]

    old_scope_ids = @paths.each_with_index.to_h { |path, i| [ path, ([ 2, 3 ].include?(i) ? [ original.first ] : original).sort ] }
    new_scope_ids = @paths.each_with_index.to_h { |path, i| [ path, ([ 2, 3 ].include?(i) ? [] : active).sort ] }
    after_edit = assert_child_delta(cursors, removed: old_scope_ids, active: new_scope_ids)

    post users_budget_undo_path(@plan.public_id), headers: { "X-Turbo-Request-Id" => "undo-replace-split" }
    assert_equal "Undid the transaction edit.", flash[:undo_status]
    assert_equal balance, @account.reload.balance
    assert_equal [ -1000, 0 ], [ posted_activity(@category), posted_activity(other) ]
    after_undo = assert_child_delta(after_edit, removed: new_scope_ids, active: old_scope_ids)

    post users_budget_redo_path(@plan.public_id), headers: { "X-Turbo-Request-Id" => "redo-replace-split" }
    assert_equal "Redid the transaction edit.", flash[:undo_status]
    assert_equal balance, @account.reload.balance
    assert_equal [ 0, -1500 ], [ posted_activity(@category), posted_activity(other) ]
    assert_child_delta(after_undo, removed: old_scope_ids, active: new_scope_ids)
  end

  test "a legacy split edit with nil snapshot sides can still replay without losing future deltas" do
    parent, original = create_split!
    sign_in_as(@user)
    patch users_budget_account_transaction_split_path(@plan.public_id, @account.public_id, parent),
      params: { split_action: "save", split: { outflow: "3.00", rows: {
        "0" => { outflow: "1.50", category_id: @category.public_id }, "1" => { outflow: "1.50" }
      } } }
    assert_response :redirect
    after_edit = list(@paths.first)
    active = children_from(after_edit, @paths.first).map { |row| row.fetch("id") }

    # Reconstruct the old edit representation: the removed rows were hard
    # deleted and an absent child in either side of the Undo image was nil.
    step = UndoStep.where(budget: @plan).sole
    old_rows = SubTransaction.where(public_id: original)
    old_ids = old_rows.pluck(:id).map(&:to_s)
    new_ids = SubTransaction.where(public_id: active).pluck(:id).map(&:to_s)
    before = step.before
    after = step.after
    old_ids.each { |id| after.fetch("sub")[id] = nil }
    new_ids.each { |id| before.fetch("sub")[id] = nil }
    old_rows.delete_all
    step.update!(before_json: before.to_json, after_json: after.to_json)

    post users_budget_undo_path(@plan.public_id), headers: { "X-Turbo-Request-Id" => "undo-legacy-split" }
    assert_equal "Undid the transaction edit.", flash[:undo_status]
    undo = list(@paths.first, last_knowledge_of_server: after_edit.fetch("server_knowledge"))
    assert_equal (original.map { |id| [ id, false ] } + active.map { |id| [ id, true ] }).sort,
      children_from(undo, @paths.first).map { |row| row.values_at("id", "deleted") }.sort

    post users_budget_redo_path(@plan.public_id), headers: { "X-Turbo-Request-Id" => "redo-legacy-split" }
    assert_equal "Redid the transaction edit.", flash[:undo_status]
    redo_delta = list(@paths.first, last_knowledge_of_server: undo.fetch("server_knowledge"))
    assert_equal (active.map { |id| [ id, false ] } + original.map { |id| [ id, true ] }).sort,
      children_from(redo_delta, @paths.first).map { |row| row.values_at("id", "deleted") }.sort
  end

  test "delta contracts retain 401, 404.2 and 429 error envelopes" do
    get @paths.first, params: { last_knowledge_of_server: 0 }
    assert_response :unauthorized
    assert_equal "not_authorized", response.parsed_body.dig("error", "name")

    get "/v1/plans/missing/transactions", headers: auth, params: { last_knowledge_of_server: 0 }
    assert_response :not_found
    assert_equal "404.2", response.parsed_body.dig("error", "id")

    199.times { get @paths.first, headers: auth, params: { last_knowledge_of_server: 0 } }
    assert_response :ok
    get @paths.first, headers: auth, params: { last_knowledge_of_server: 0 }
    assert_response :too_many_requests
    assert_equal "429", response.parsed_body.dig("error", "id")
    assert_equal "too_many_requests", response.parsed_body.dig("error", "name")
  end

  private
    def auth = { "Authorization" => "Bearer #{@token}" }

    def create_row!(amount:, account: @account, approved: true)
      post @paths.first, params: { transaction: { account_id: account.public_id, category_id: @category.public_id,
        payee_id: @payee.public_id, date: @month.iso8601, amount: amount, approved: approved } }, headers: auth, as: :json
      assert_response :created
      response.parsed_body.dig("data", "transaction", "id")
    end

    def create_split!(approved: true)
      post @paths.first, params: { transaction: { account_id: @account.public_id, date: @month.iso8601,
        amount: -3000, approved: approved,
        subtransactions: [ { amount: -1000, category_id: @category.public_id, payee_id: @payee.public_id }, { amount: -2000 } ] } }, headers: auth, as: :json
      assert_response :created
      parent = response.parsed_body.dig("data", "transaction")
      children = parent.fetch("subtransactions").sort_by { |row| row.fetch("category_id").nil? ? 1 : 0 }
      [ parent.fetch("id"), children.map { |row| row.fetch("id") } ]
    end

    def list(path, **params)
      get path, headers: auth, params: params
      assert_response :ok
      response.parsed_body.fetch("data")
    end

    def child_ids(data, deleted:)
      data.fetch("transactions").select { |row| row["type"] == "subtransaction" && row.fetch("deleted") == deleted }.map { |row| row.fetch("id") }.sort
    end

    def assert_child_delta(cursors, removed:, active:)
      changes = {}
      newest = @paths.to_h do |path|
        snapshot = list(path)
        before = list(path, last_knowledge_of_server: cursors.fetch(path))
        after = list(path, last_knowledge_of_server: snapshot.fetch("server_knowledge"))
        assert_equal active.fetch(path).map { |id| [ id, false ] }, children_from(snapshot, path).map { |row| row.values_at("id", "deleted") }.sort, path
        changes[path] = children_from(before, path).map { |row| row.values_at("id", "deleted") }.sort
        assert_empty children_from(after, path), path
        [ path, snapshot.fetch("server_knowledge") ]
      end
      expected = @paths.to_h do |path|
        [ path, (removed.fetch(path).map { |id| [ id, true ] } + active.fetch(path).map { |id| [ id, false ] }).sort ]
      end
      assert_equal expected, changes
      newest
    end

    def children_from(data, path)
      rows = data.fetch("transactions")
      return rows.flat_map { |row| row.fetch("subtransactions") } if path == @paths.first

      rows.select { |row| row["type"] == "subtransaction" }
    end

    def posted_activity(category) = category.month_categories.find_by(month: @month)&.activity.to_i

    def rows(data) = data.fetch("transactions").map { |row| row.values_at("id", "deleted") }
end
