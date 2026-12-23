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

  # Five years of month rows across ten categories and three cards. Each month
  # row used to cost a save, its knowledge stamps (the replacement and every
  # card payment category) and one movement group plus movement: 15,163 SQL
  # statements and 5.6 seconds locally, past SQLite's 5-second busy wait.
  test "replacement merges many months of rows and movements in bulk" do
    plan, headers, user = many_month_plan("category-month-migration@example.com")
    group = plan.category_groups.find_by!(name: "Outgoing group")
    keep = plan.categories.find_by!(name: "Replacement")
    sources = group.categories.order(:id).to_a
    months = MonthCategory.where(category: sources).distinct.order(:month).pluck(:month)
    expected = months.index_with do |month|
      rows = MonthCategory.where(category: sources + [ keep ], month: month)
      [ rows.sum(:budgeted), rows.sum(:activity), rows.sum(:credit_activity) ]
    end
    moves = MonthCategory.where(category: sources).where.not(budgeted: 0).order(:id).pluck(:category_id, :month, :budgeted)
    cursor = plan.reload.server_knowledge
    before_user = user.reload.server_knowledge

    queries = count_queries do
      delete "/v1/plans/#{plan.public_id}/category_groups/#{group.public_id}", params: { replacement_category_id: keep.public_id }, headers: headers
      assert_response :ok
    end
    assert_operator queries, :<, 250, "category replacement issued #{queries} SQL queries for #{moves.size} month rows"
    assert_equal expected, MonthCategory.where(category: keep, month: months).order(:month).to_h { |row| [ row.month, [ row.budgeted, row.activity, row.credit_activity ] ] }
    assert_empty MonthCategory.where(category: sources)
    assert_equal plan.reload.server_knowledge - cursor, user.reload.server_knowledge - before_user

    get "/v1/plans/#{plan.public_id}/money_movements", params: { last_knowledge_of_server: cursor }, headers: headers
    movements = response.parsed_body.dig("data", "money_movements")
    public_ids = Category.where(id: moves.map(&:first)).pluck(:id, :public_id).to_h
    assert_equal moves.map { |id, month, budgeted| [ month.iso8601, *(budgeted.positive? ? [ public_ids[id], keep.public_id ] : [ keep.public_id, public_ids[id] ]), budgeted.abs ] },
      movements.map { |row| row.values_at("month", "from_category_id", "to_category_id", "amount") }
    assert movements.all? { |row| row["performed_by_user_id"] == user.public_id } if user.respond_to?(:public_id)
    get "/v1/plans/#{plan.public_id}/money_movement_groups", params: { last_knowledge_of_server: cursor }, headers: headers
    assert_equal movements.pluck("money_movement_group_id"), response.parsed_body.dig("data", "money_movement_groups").pluck("id")
    stamps = plan.money_movements.where("knowledge > ?", cursor).pluck(:knowledge) + plan.money_movement_groups.where("knowledge > ?", cursor).pluck(:knowledge)
    assert_equal stamps.uniq.size, stamps.size
    get "/v1/plans/#{plan.public_id}/categories", params: { last_knowledge_of_server: cursor }, headers: headers
    changed = response.parsed_body.dig("data", "category_groups").flat_map { |row| row["categories"] }.pluck("id")
    assert_equal (sources.map(&:public_id) + [ keep.public_id ] + plan.categories.where.not(payment_account_id: nil).pluck(:public_id)).sort, changed.sort
  end

  test "returning assigned money records many months of movements in bulk" do
    plan, headers, user = many_month_plan("category-month-refund@example.com", activity: false)
    group = plan.category_groups.find_by!(name: "Outgoing group")
    sources = group.categories.order(:id).to_a
    moves = MonthCategory.where(category: sources).where.not(budgeted: 0).order(:category_id, :month).pluck(:category_id, :month, :budgeted)
    cursor = plan.reload.server_knowledge

    queries = count_queries do
      delete "/v1/plans/#{plan.public_id}/category_groups/#{group.public_id}", params: { return_assigned: "true" }, headers: headers
      assert_response :ok
    end
    assert_operator queries, :<, 250, "returning assigned money issued #{queries} SQL queries for #{moves.size} month rows"
    get "/v1/plans/#{plan.public_id}/money_movements", params: { last_knowledge_of_server: cursor }, headers: headers
    public_ids = Category.where(id: moves.map(&:first)).pluck(:id, :public_id).to_h
    assert_equal moves.map { |id, month, budgeted| [ month.iso8601, *(budgeted.positive? ? [ public_ids[id], nil ] : [ nil, public_ids[id] ]), budgeted.abs ] },
      response.parsed_body.dig("data", "money_movements").map { |row| row.values_at("month", "from_category_id", "to_category_id", "amount") }
    assert_equal 0, MonthCategory.where(category: sources).count
    assert_operator plan.reload.server_knowledge, :>=, cursor + moves.size * 2
  end

  private
    def count_queries(&block)
      queries = 0
      count_sql = ->(*, payload) { queries += 1 unless payload[:cached] || %w[SCHEMA TRANSACTION].include?(payload[:name]) }
      start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      ActiveSupport::Notifications.subscribed(count_sql, "sql.active_record", &block)
      warn format("CAT484-MONTHS SQL=%d seconds=%.3f", queries, Process.clock_gettime(Process::CLOCK_MONOTONIC) - start) if ENV["BUDGETIFY_484_MEASURE"] == "1"
      queries
    end

    # Month rows are inserted directly: positive, negative and zero amounts,
    # some months the replacement already has, card spending in credit_activity.
    def many_month_plan(email, activity: true)
      user = User.create!(email_address: email, password: "password123")
      session = user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test")
      headers = { "Authorization" => "Bearer #{session.generate_api_token!}" }
      plan = user.budgets.create!(name: "Many months plan")
      Account.open!(budget: plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 2_000_000 })
      3.times { |index| Account.open!(budget: plan, attributes: { "name" => "Card #{index + 1}", "type" => "creditCard", "balance" => 0 }) }
      group = plan.category_groups.create!(name: "Outgoing group")
      keep = plan.category_groups.create!(name: "Kept group").categories.create!(budget: plan, name: "Replacement")
      sources = Array.new(10) { |index| group.categories.create!(budget: plan, name: "Source #{index + 1}") }
      first = Date.current.beginning_of_month << 59
      now = Time.current
      rows = sources.each_with_index.flat_map do |source, index|
        Array.new(60) do |offset|
          { category_id: source.id, month: first >> offset, budgeted: [ 10_000, -2_500, 0 ][(index + offset) % 3],
            activity: activity ? -4_000 - index : 0, credit_activity: activity && offset.even? ? -1_000 : 0, created_at: now, updated_at: now }
        end
      end
      rows += Array.new(30) { |offset| { category_id: keep.id, month: first >> (offset * 2), budgeted: 1_000, activity: -500, credit_activity: 0, created_at: now, updated_at: now } }
      MonthCategory.insert_all!(rows)
      [ plan, headers, user ]
    end
end

# #484/#442: month-row totals must be checked in Ruby before the upsert, so an
# overflowing merge refuses the deletion cleanly instead of storing a REAL in
# SQLite. Seeded through MonthAssignment.set! and month rows, nothing mocked.
class CategoryRemovalRangeTest < ActionDispatch::IntegrationTest
  MIN = AmountRange::RANGE.begin
  MAX = AmountRange::RANGE.end
  COLUMNS = %w[budgeted activity credit_activity].freeze

  test "a month-row merge that overflows refuses with CategoryRemoval::Blocked and writes nothing" do
    COLUMNS.each do |column|
      [ [ MAX - 10, 100 ], [ MIN + 10, -100 ] ].each do |replacement_amount, source_amount|
        plan, headers, user, group, source, keep, month = range_plan(column, replacement_amount, source_amount)
        cursor = plan.reload.server_knowledge
        user_cursor = user.reload.server_knowledge
        movements = plan.money_movements.count
        movement_groups = plan.money_movement_groups.count

        error = assert_raises(CategoryRemoval::Blocked) do
          CategoryRemoval.delete_group!(group, replacement: keep, user: user)
        end
        assert_equal AmountRange::CATEGORY_MONTH, error.message
        assert_equal "integer", sqlite_type(plan, column, keep, month)
        assert_equal replacement_amount, MonthCategory.find_by!(category: keep, month: month).public_send(column)
        refute group.reload.deleted?
        refute source.reload.deleted?
        assert_equal [ movements, movement_groups, cursor, user_cursor ],
          [ plan.money_movements.count, plan.money_movement_groups.count, plan.reload.server_knowledge, user.reload.server_knowledge ]
      end
    end
  end

  test "DELETE category_groups returns the normal error envelope on an overflow" do
    plan, headers, user, group, source, keep, month = range_plan("budgeted", MAX - 10, 100)
    cursor = plan.reload.server_knowledge
    delete "/v1/plans/#{plan.public_id}/category_groups/#{group.public_id}",
      params: { replacement_category_id: keep.public_id }, headers: headers
    assert_response :unprocessable_entity
    assert_equal({ "id" => "422", "name" => "unprocessable_entity", "detail" => AmountRange::CATEGORY_MONTH },
      response.parsed_body.fetch("error"))
    assert_equal "integer", sqlite_type(plan, "budgeted", keep, month)
    assert_equal MAX - 10, MonthCategory.find_by!(category: keep, month: month).budgeted
    refute group.reload.deleted?
    refute source.reload.deleted?
    assert_equal 0, plan.money_movements.where("knowledge > ?", cursor).count
    assert_equal cursor, plan.reload.server_knowledge
  end

  private
    def range_plan(column, replacement_amount, source_amount)
      user = User.create!(email_address: "range-delete-#{SecureRandom.hex(6)}@example.com", password: "password123")
      session = user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test")
      headers = { "Authorization" => "Bearer #{session.generate_api_token!}" }
      plan = user.budgets.create!(name: "Range deletion plan")
      group = plan.category_groups.create!(name: "Outgoing")
      source = group.categories.create!(budget: plan, name: "Source")
      keep = plan.category_groups.create!(name: "Kept").categories.create!(budget: plan, name: "Replacement")
      month = Date.current.beginning_of_month
      if column == "budgeted"
        MonthAssignment.set!(budget: plan, category: keep, month: month, amount: replacement_amount, user: user)
        MonthAssignment.set!(budget: plan, category: source, month: month, amount: source_amount, user: user)
      else
        keep.month_categories.create!(month: month, column => replacement_amount)
        source.month_categories.create!(month: month, column => source_amount)
      end
      [ plan, headers, user, group, source, keep, month ]
    end

    def sqlite_type(plan, column, category, month)
      MonthCategory.connection.select_value(<<~SQL.squish)
        SELECT typeof(#{column}) FROM month_categories
        WHERE category_id = #{category.id} AND month = #{MonthCategory.connection.quote(month)}
      SQL
    end
end
