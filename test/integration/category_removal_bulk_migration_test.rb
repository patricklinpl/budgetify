require "test_helper"

class CategoryRemovalBulkMigrationTest < ActionDispatch::IntegrationTest
  test "mixed migration preserves the existing row and delta semantics" do
    user = User.create!(email_address: "category-mixed-migration@example.com", password: "password123")
    session = user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test")
    headers = { "Authorization" => "Bearer #{session.generate_api_token!}" }
    plan = user.budgets.create!(name: "Mixed migration plan")
    account = Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 2_000_000 })
    group = plan.category_groups.create!(name: "Outgoing group")
    keep = plan.category_groups.create!(name: "Kept group").categories.create!(budget: plan, name: "Replacement")
    low, high = %w[Low High].map { |name| group.categories.create!(budget: plan, name: name) }
    path = "/v1/plans/#{plan.public_id}"
    date = Date.current
    writer = TransactionWriter.new(plan)
    posted, split = Transaction.transaction do
      [ writer.persist_new!(writer.build("account_id" => account.public_id, "date" => date.iso8601, "category_id" => low.public_id, "amount" => -2_000)),
        writer.persist_new!(writer.build("account_id" => account.public_id, "date" => date.iso8601, "amount" => -3_000,
          "subtransactions" => [ { "category_id" => high.public_id, "amount" => -1_000 }, { "category_id" => keep.public_id, "amount" => -2_000 } ])) ]
    end
    split_line, unchanged_line = split.sub_transactions.order(:id).to_a
    old_line = split.all_sub_transactions.create!(category: high, deleted: true, amount: -900)
    removed = plan.transactions.create!(account: account, category: low, date: date, deleted: true, amount: -1_500)

    direct = first = second = active_line = removed_line = nil
    travel_to 1.day.ago do
      schedules = plan.scheduled_transactions
      attrs = { account: account, date_first: date.tomorrow, date_next: date.tomorrow, frequency: "monthly", amount: -1_000 }
      direct = schedules.create!(**attrs, category: low)
      first, second = [ schedules.create!(**attrs), schedules.create!(**attrs, deleted: true) ]
      active_line = first.scheduled_sub_transactions.create!(category: high, amount: -1_000)
      removed_line = second.scheduled_sub_transactions.create!(category: low, amount: -1_000, deleted: true)
      first.scheduled_sub_transactions.create!(category: high, amount: 0) # The parent is stamped once.
    end
    cursor = plan.reload.server_knowledge
    balance = account.reload.balance
    before_times = [ direct, first, second, active_line, removed_line ].map(&:updated_at)
    get "#{path}/transactions", params: { last_knowledge_of_server: cursor }, headers: headers
    assert_empty response.parsed_body.dig("data", "transactions")

    delete "#{path}/category_groups/#{group.public_id}", params: { replacement_category_id: keep.public_id }, headers: headers
    assert_response :ok
    assert_equal [ keep.id, keep.id, keep.id, keep.id, keep.id, keep.id ], [ posted, split_line, direct, active_line, removed_line, unchanged_line ].map { |row| row.reload.category_id }
    assert_equal [ high.id, low.id ], [ old_line.reload.category_id, removed.reload.category_id ]
    assert_equal balance, account.reload.balance
    expected_objects = [ posted, split_line, direct, first, second ]
    stamps = expected_objects.map { |row| row.reload.knowledge - cursor }
    after_times = [ direct, first, second, active_line, removed_line ].map { |row| row.reload.updated_at }
    times_changed = before_times.zip(after_times).map { |before, after| before != after }
    puts "CAT484-MIXED stamps=#{stamps.inspect} times_changed=#{times_changed.inspect}" if ENV["BUDGETIFY_484_MEASURE"] == "1"
    assert_equal [ 1, 2, 3, 5, 4 ], stamps
    assert_equal [ true, true, true, true, true ], times_changed
    assert [ unchanged_line, old_line, removed ].all? { |row| row.knowledge <= cursor }

    get "#{path}/categories/#{keep.public_id}/transactions", params: { last_knowledge_of_server: cursor }, headers: headers
    assert_response :ok
    rows = response.parsed_body.dig("data", "transactions")
    assert_equal [ posted.public_id, split_line.public_id ].sort, rows.pluck("id").sort
    assert_equal [ keep.public_id ], rows.pluck("category_id").uniq
    get "#{path}/scheduled_transactions", params: { last_knowledge_of_server: cursor }, headers: headers
    assert_response :ok
    schedules = response.parsed_body.dig("data", "scheduled_transactions")
    assert_equal [ direct.public_id, first.public_id, second.public_id ].sort, schedules.pluck("id").sort
    assert schedules.find { |row| row["id"] == second.public_id }.fetch("deleted")
    assert_equal [ keep.public_id ], schedules.find { |row| row["id"] == first.public_id }.fetch("subtransactions").pluck("category_id").uniq
  end

  test "replacement migrates a generated group without per-row database writes" do
    user = User.create!(email_address: "category-bulk-migration@example.com", password: "password123")
    session = user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test")
    headers = { "Authorization" => "Bearer #{session.generate_api_token!}" }
    plan = user.budgets.create!(name: "Generated migration plan")
    account = Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 2_000_000 })
    group = plan.category_groups.create!(name: "Outgoing group")
    keep = plan.category_groups.create!(name: "Kept group").categories.create!(budget: plan, name: "Replacement")
    sources = Array.new(10) { |index| group.categories.create!(budget: plan, name: "Source #{index + 1}") }
    month = Date.current.beginning_of_month
    size = ENV["BUDGETIFY_484_MEASURE"] == "1" ? 5_000 : 250
    amount = -101
    sources.each do |source|
      MonthCategory.create!(category: source, month: month, budgeted: 10_000, activity: amount * (size / sources.size))
    end
    MonthCategory.create!(category: keep, month: month, budgeted: 73_000)

    # Build the synthetic ledger before timing the request. Its posted activity and
    # cash balance match the inserted rows; public IDs stay the same after the move.
    cursor = plan.reload.server_knowledge
    Array.new(size) do |index|
      { budget_id: plan.id, account_id: account.id, category_id: sources[index % sources.size].id,
        public_id: "generated-expense-#{index + 1}", date: Date.current, amount: amount, knowledge: cursor + index + 1 }
    end.each_slice(500) { |rows| Transaction.insert_all!(rows) }
    cursor += size
    plan.update_columns(server_knowledge: cursor)
    user.update_columns(server_knowledge: user.reload.server_knowledge + size)
    account.update_columns(balance: account.balance + size * amount, uncleared_balance: size * amount)
    before_balance = account.reload.balance
    before_user = user.reload.server_knowledge

    queries = 0
    count_sql = ->(*, payload) { queries += 1 unless payload[:cached] || %w[SCHEMA TRANSACTION].include?(payload[:name]) }
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    ActiveSupport::Notifications.subscribed(count_sql, "sql.active_record") do
      delete "/v1/plans/#{plan.public_id}/category_groups/#{group.public_id}", params: { replacement_category_id: keep.public_id }, headers: headers
      assert_response :ok
    end
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start
    warn format("CAT484 rows=%d SQL=%d seconds=%.3f", size, queries, elapsed) if ENV["BUDGETIFY_484_MEASURE"] == "1"
    assert_equal size, response.parsed_body.dig("data", "migration", "transactions")
    assert group.reload.deleted?
    assert sources.all? { |source| source.reload.deleted? }

    migrated = plan.transactions.not_deleted.where(category: keep).order(:id)
    assert_equal size, migrated.count
    assert_equal size * amount, migrated.sum(:amount)
    assert_equal (1..size).map { |index| "generated-expense-#{index}" }, migrated.pluck(:public_id)
    assert_equal (cursor + 1..cursor + size).to_a, migrated.pluck(:knowledge)
    assert_equal [ 173_000, size * amount, 0 ], MonthCategory.find_by!(category: keep, month: month).values_at(:budgeted, :activity, :credit_activity)
    assert_equal before_balance, account.reload.balance
    assert_equal plan.reload.server_knowledge - cursor, user.reload.server_knowledge - before_user

    get "/v1/plans/#{plan.public_id}/transactions", params: { last_knowledge_of_server: cursor }, headers: headers
    assert_response :ok
    data = response.parsed_body.fetch("data")
    assert_equal plan.server_knowledge, data.fetch("server_knowledge")
    assert_equal migrated.pluck(:public_id).sort, data.fetch("transactions").pluck("id").sort
    assert_equal [ keep.public_id ], data.fetch("transactions").pluck("category_id").uniq
    get "/v1/plans/#{plan.public_id}/transactions", params: { last_knowledge_of_server: data.fetch("server_knowledge") }, headers: headers
    assert_response :ok
    assert_empty response.parsed_body.dig("data", "transactions")
    assert_operator queries, :<, 750, "category replacement issued #{queries} SQL queries for #{size} rows"
  end
end
