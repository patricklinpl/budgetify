require "test_helper"

# #461 [engineering]: a reference rename is a delta of that reference,
# not a change to every posted or scheduled transaction pointing at it.
# The YNAB public API behavior for rename-only deltas is unverified.
class RenameDeltaContractTest < ActionDispatch::IntegrationTest
  setup do
    today = Date.new(2026, 12, 18)
    travel_to today
    user = User.create!(email_address: "rename-delta-461@example.test", password: "password123")
    token = user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    @headers = { "Authorization" => "Bearer #{token}" }
    @plan = PlanLifecycle.create_plan(user, name: "Rename delta demo")
    @base = "/v1/plans/#{@plan.public_id}"
    @checking = @plan.accounts.create!(name: "Checking", type: "checking")
    @market = @plan.payees.create!(name: "Market")
    @food = @plan.category_groups.create!(name: "Food group").categories.create!(budget: @plan, name: "Groceries")
    @later = today + 7
  end

  test "rename-only deltas update cached labels by ID without restamping posted and scheduled rows or lines" do
    ordinary = post_row(payee_id: @market.public_id, category_id: @food.public_id)
    split = post_row(payee_name: "Split shop", subtransactions: [ { amount: -1_000, payee_id: @market.public_id, category_id: @food.public_id } ])
    schedule = schedule_row
    scheduled_split = @plan.scheduled_transactions.create!(account: @checking, date_first: @later, date_next: @later,
      frequency: "monthly", amount: -1_000, payee: @market)
    scheduled_split.scheduled_sub_transactions.create!(amount: -1_000, payee: @market, category: @food)

    feeds = %w[accounts payees categories transactions scheduled_transactions]
    baseline = feeds.index_with { |feed| read_feed(feed) }
    scopes = [ "accounts/#{@checking.public_id}", "categories/#{@food.public_id}", "payees/#{@market.public_id}", "months/#{Date.current.beginning_of_month.iso8601}" ]
      .map { |parent| "#{parent}/transactions" }.index_with { |feed| read_feed(feed).fetch("server_knowledge") }
    posted = baseline.fetch("transactions").fetch("transactions").index_by { |row| row.fetch("id") }
    scheduled = baseline.fetch("scheduled_transactions").fetch("scheduled_transactions").index_by { |row| row.fetch("id") }
    assert_equal [ "Checking", "Market", "Groceries" ], names(posted.fetch(ordinary.fetch("id")))
    assert_equal [ "Checking", "Market", "Groceries" ], names(scheduled.fetch(schedule.fetch("id")))
    assert_equal [ "Market", "Groceries" ], child_names(posted.fetch(split.fetch("id")))
    assert_equal [ "Market", "Groceries" ], child_names(scheduled.fetch(scheduled_split.public_id))

    rename("payees", @market, "Market Hall")
    rename("categories", @food, "Food shop")
    rename("accounts", @checking, "Daily checking")

    deltas = feeds.index_with { |feed| read_feed(feed, baseline.fetch(feed).fetch("server_knowledge")) }
    assert_empty deltas.fetch("transactions").fetch("transactions")
    assert_empty deltas.fetch("scheduled_transactions").fetch("scheduled_transactions")
    scopes.each do |feed, cursor|
      delta = read_feed(feed, cursor)
      assert_empty delta.fetch("transactions"), "rename-only delta for #{feed}"
      assert_operator delta.fetch("server_knowledge"), :>, cursor
    end
    expected = { "accounts" => [ @checking, "Daily checking" ], "payees" => [ @market, "Market Hall" ], "categories" => [ @food, "Food shop" ] }
    reference_indexes = expected.to_h do |feed, (record, name)|
      updates = reference_rows(feed, deltas.fetch(feed)).index_by { |row| row.fetch("id") }
      assert_equal name, updates.fetch(record.public_id).fetch("name")
      initial = reference_rows(feed, baseline.fetch(feed)).index_by { |row| row.fetch("id") }
      [ feed, initial.merge(updates) ]
    end
    expected_names = [ "Daily checking", "Market Hall", "Food shop" ]
    assert_equal expected_names, joined_names(posted.fetch(ordinary.fetch("id")), reference_indexes)
    assert_equal expected_names, joined_names(scheduled.fetch(schedule.fetch("id")), reference_indexes)
    [ posted.fetch(split.fetch("id")), scheduled.fetch(scheduled_split.public_id) ].each do |row|
      assert_equal expected_names, joined_names(row.fetch("subtransactions").sole.merge("account_id" => row["account_id"]), reference_indexes)
      assert_equal "Split", row.fetch("category_name")
    end
    assert_equal expected_names, names(read_feed("transactions").fetch("transactions").find { |row| row["id"] == ordinary["id"] })
    assert_equal expected_names, names(read_feed("scheduled_transactions").fetch("scheduled_transactions").find { |row| row["id"] == schedule["id"] })

    # The cursor from each empty transaction delta still advances and must be
    # saved separately from the reference feeds. A later row edit is returned.
    put "#{@base}/transactions/#{ordinary.fetch('id')}", params: { transaction: { memo: "After rename" } }, headers: @headers, as: :json
    assert_response :ok
    put "#{@base}/scheduled_transactions/#{schedule.fetch('id')}", params: { scheduled_transaction: schedule_attrs.merge(memo: "After rename") }, headers: @headers, as: :json
    assert_response :ok
    { "transactions" => ordinary, "scheduled_transactions" => schedule }.each do |feed, row|
      before, after_rename = [ baseline, deltas ].map { |s| s.fetch(feed).fetch("server_knowledge") }
      assert_operator after_rename, :>, before
      next_result = read_feed(feed, after_rename).fetch(feed).sole
      assert_equal [ row.fetch("id"), "After rename", *expected_names ], [ next_result.fetch("id"), next_result.fetch("memo"), *names(next_result) ]
    end
  end

  test "renaming a card also updates its transfer payee and payment category feeds" do
    card = @plan.accounts.create!(name: "Visa old", type: "creditCard")
    payment = post_row(transfer_account_id: card.public_id)
    transfer_id = payment.fetch("payee_id")
    payment_category_id = card.reload.payment_category.public_id
    baseline = %w[accounts payees categories transactions].index_with { |feed| read_feed(feed).fetch("server_knowledge") }

    rename("accounts", card, "Visa new")

    assert_empty read_feed("transactions", baseline.fetch("transactions")).fetch("transactions")
    expected = { "accounts" => [ card.public_id, "Visa new" ], "payees" => [ transfer_id, "Transfer : Visa new" ],
                 "categories" => [ payment_category_id, "Visa new" ] }
    expected.each do |feed, (id, name)|
      change = reference_rows(feed, read_feed(feed, baseline.fetch(feed))).find { |row| row["id"] == id }
      assert_equal name, change.fetch("name")
    end
    assert_equal "Transfer : Visa new", read_feed("transactions").fetch("transactions").find { |row| row["id"] == payment["id"] }.fetch("payee_name")
  end

  private
    def read_feed(feed, cursor = nil)
      get "#{@base}/#{feed}", params: cursor ? { last_knowledge_of_server: cursor } : {}, headers: @headers
      assert_response :ok
      response.parsed_body.fetch("data")
    end

    def reference_rows(feed, payload)
      return payload.fetch(feed) unless feed == "categories"

      payload.fetch("category_groups").flat_map { |group| group.fetch("categories") }
    end

    def rename(feed, record, name)
      key = { "accounts" => :account, "payees" => :payee, "categories" => :category }.fetch(feed)
      patch "#{@base}/#{feed}/#{record.public_id}", params: { key => { name: name } }, headers: @headers, as: :json
      assert_response :ok
    end

    def post_row(**attributes)
      transaction = { account_id: @checking.public_id, date: Date.current.iso8601, amount: -1_000 }.merge(attributes)
      post "#{@base}/transactions", params: { transaction: transaction }, headers: @headers, as: :json
      assert_response :created
      response.parsed_body.dig("data", "transaction")
    end

    def schedule_attrs
      { account_id: @checking.public_id, date: @later.iso8601, amount: -1_000, frequency: "monthly", payee_id: @market.public_id, category_id: @food.public_id }
    end

    def schedule_row
      post "#{@base}/scheduled_transactions", params: { scheduled_transaction: schedule_attrs }, headers: @headers, as: :json
      assert_response :created
      response.parsed_body.dig("data", "scheduled_transaction")
    end

    def names(row) = row.values_at("account_name", "payee_name", "category_name")

    def child_names(row) = row.fetch("subtransactions").sole.values_at("payee_name", "category_name")

    def joined_names(row, indexes)
      { "account_id" => "accounts", "payee_id" => "payees", "category_id" => "categories" }.map do |field, feed|
        indexes.fetch(feed).dig(row[field], "name")
      end
    end
end
