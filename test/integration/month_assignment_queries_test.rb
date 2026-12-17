require "test_helper"

# [engineering] #462: the assignment now runs in one write transaction. One v1
# PATCH of a month category must not cost more queries than before, apart from
# the BEGIN and COMMIT of that transaction. Synthetic data.
class MonthAssignmentQueriesTest < ActionDispatch::IntegrationTest
  # Queries of one PATCH on the code before the transaction (first assignment,
  # then a change of an existing row), counted without SCHEMA lookups.
  QUERIES_BEFORE = { first: 28, existing: 27 }.freeze
  TRANSACTION_QUERIES = 2

  setup do
    Rails.cache.clear
    @user = User.create!(email_address: "assign-queries@example.com", password: "password123")
    @token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    @plan = @user.budgets.create!(name: "Everyday")
    @category = @plan.category_groups.create!(name: "Bills").categories.create!(budget: @plan, name: "Rent")
  end

  teardown { Rails.cache.clear }

  test "a first assignment costs at most the BEGIN and COMMIT more" do
    count = count_queries { patch_budgeted(10_000) }

    assert_operator count, :<=, QUERIES_BEFORE.fetch(:first) + TRANSACTION_QUERIES
  end

  test "a change of an existing row costs at most the BEGIN and COMMIT more" do
    patch_budgeted(10_000)
    count = count_queries { patch_budgeted(25_000) }

    assert_operator count, :<=, QUERIES_BEFORE.fetch(:existing) + TRANSACTION_QUERIES
  end

  private
    def patch_budgeted(amount)
      patch "/v1/plans/#{@plan.public_id}/months/current/categories/#{@category.public_id}",
        params: { category: { budgeted: amount } },
        headers: { "Authorization" => "Bearer #{@token}" }, as: :json
      assert_response :success
    end

    def count_queries
      count = 0
      counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
      count
    end
end
