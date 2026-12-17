require "test_helper"

# #453: the `note` of a month in the months list and detail is the stored text
# of the plan's PlanMonthNote, null without one or when it is blank. The API
# has no endpoint that writes it (the spec has none) [engineering], so the notes
# are written through the web editor, which is what a client's delta sees.
class MonthNotesApiTest < ActionDispatch::IntegrationTest
  TURBO = { "X-Turbo-Request-Id" => "t1" }.freeze

  setup do
    Rails.cache.clear
    travel_to Time.utc(2026, 12, 16)
    @user = User.create!(email_address: "month-notes-api@example.com", password: "password123")
    sign_in_as(@user)
    @token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    @plan = PlanLifecycle.create_plan(@user, name: "Notes")
    @plan.update_column(:created_at, Time.utc(2026, 10, 1))
  end

  teardown do
    Rails.cache.clear
  end

  test "a month with no note has a null note in the list and the detail" do
    assert_equal [ nil, nil, nil ], listed.map { |month| month.fetch("note") }
    assert_nil detail("2026-11-01").fetch("note")
  end

  test "a stored note is the month's note in the list and the detail, and only that month's" do
    write_note("2026-11", "Moved the car fund\nsecond line")

    assert_equal [ nil, "Moved the car fund\nsecond line", nil ], listed.map { |month| month.fetch("note") }
    assert_equal "Moved the car fund\nsecond line", detail("2026-11-01").fetch("note")
    assert_nil detail("2026-12-01").fetch("note")
  end

  test "a note that is only blanks is null" do
    @plan.plan_month_notes.create!(month: Date.new(2026, 11, 1), body: "  \n ")

    assert_nil listed.find { |month| month.fetch("month") == "2026-11-01" }.fetch("note")
    assert_nil detail("2026-11-01").fetch("note")
  end

  test "a changed, an emptied and a deleted note each reach a months delta, list and detail" do
    write_note("2026-11", "first")
    knowledge = @plan.reload.server_knowledge

    write_note("2026-11", "changed")
    assert_equal "changed", delta(knowledge).find { |month| month.fetch("month") == "2026-11-01" }.fetch("note")
    assert_equal "changed", detail("2026-11-01").fetch("note")

    knowledge = @plan.reload.server_knowledge
    write_note("2026-11", "")
    assert_equal [ nil, nil, nil ], delta(knowledge).map { |month| month.fetch("note") }
    assert_nil detail("2026-11-01").fetch("note")

    write_note("2026-12", "again")
    knowledge = @plan.reload.server_knowledge
    @plan.plan_month_notes.delete_all
    @plan.stamp_month_summaries!
    assert_equal [ nil, nil, nil ], delta(knowledge).map { |month| month.fetch("note") }
    assert_equal [ nil, nil, nil ], listed.map { |month| month.fetch("note") }
  end

  test "an unchanged note gives an empty delta" do
    write_note("2026-11", "same")
    knowledge = @plan.reload.server_knowledge
    write_note("2026-11", "same")

    assert_equal [], delta(knowledge)
  end

  test "another plan's note never appears" do
    other = PlanLifecycle.create_plan(@user, name: "Other")
    other.update_column(:created_at, Time.utc(2026, 10, 1))
    other.plan_month_notes.create!(month: Date.new(2026, 11, 1), body: "not this plan")

    assert_equal [ nil, nil, nil ], listed.map { |month| month.fetch("note") }
    assert_nil detail("2026-11-01").fetch("note")
  end

  test "the list reads every note with one query" do
    write_note("2026-10", "a")
    write_note("2026-11", "b")
    queries = []
    callback = ->(*, payload) { queries << payload[:sql] if payload[:sql].include?("plan_month_notes") }
    ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { listed }

    assert_equal 1, queries.size
  end

  private
    def listed
      get "/v1/plans/#{@plan.public_id}/months", headers: auth_headers
      assert_response :ok
      response.parsed_body.dig("data", "months")
    end

    def delta(knowledge)
      get "/v1/plans/#{@plan.public_id}/months", headers: auth_headers, params: { last_knowledge_of_server: knowledge }
      assert_response :ok
      response.parsed_body.dig("data", "months")
    end

    def detail(month)
      get "/v1/plans/#{@plan.public_id}/months/#{month}", headers: auth_headers
      assert_response :ok
      response.parsed_body.dig("data", "month")
    end

    def write_note(month, body)
      patch users_budget_month_note_path(@plan.public_id, month), params: { note: { body: body } }, headers: TURBO
      assert_response :see_other
    end

    def auth_headers
      { "Authorization" => "Bearer #{@token}" }
    end
end
