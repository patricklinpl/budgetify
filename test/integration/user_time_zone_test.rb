require "test_helper"

class UserTimeZoneTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    @user.update!(time_zone: nil)
    @plan = PlanLifecycle.create_plan(@user, name: "Local calendar")
    @account = @plan.accounts.create!(name: "Bank", type: "checking")
  end

  test "only successful authentication can seed the first valid browser zone" do
    login("America/Vancouver", password: "wrong")
    assert_response :unauthorized
    assert_nil @user.reload.time_zone
    login("Invalid/Zone")
    assert_response :ok
    assert_nil @user.reload.time_zone
    assert_equal "UTC", @user.calendar_zone
    login("America/Vancouver")
    assert_response :ok
    assert_equal "America/Vancouver", @user.reload.time_zone
    login("Asia/Tokyo")
    assert_response :ok
    assert_equal "America/Vancouver", @user.reload.time_zone
  end

  test "changing the account zone is authenticated, scoped, and rejects unknown or malformed values" do
    patch users_time_zone_path, params: { time_zone: "Asia/Tokyo" }
    assert_redirected_to users_sign_in_path
    assert_nil @user.reload.time_zone

    sign_in_as(@user)
    patch users_time_zone_path, params: { time_zone: "Asia/Tokyo", user_id: users(:two).id }
    assert_redirected_to users_budgets_path
    assert_equal "UTC", users(:two).reload.time_zone
    assert_equal "Asia/Tokyo", @user.reload.time_zone
    [ "No/Such_Zone", "", [ "UTC" ], nil ].each do |invalid|
      patch users_time_zone_path, params: { time_zone: invalid }
      assert_redirected_to users_budgets_path
      assert_equal "Choose a valid time zone.", flash[:alert]
      assert_equal "Asia/Tokyo", @user.reload.time_zone
    end
  end

  test "web dates on either side of the month boundary and v1 UTC current are isolated" do
    login("America/Vancouver")
    token = response.parsed_body.fetch("session_token")
    travel_to Time.utc(2027, 1, 1, 2) do
      assert_web_calendar("2026-12-31", "December 2026")
      assert_api_month(token, "2027-01-01")
      assert_web_calendar("2026-12-31", "December 2026")
      patch users_time_zone_path, params: { time_zone: "Asia/Tokyo" }
    end
    travel_to Time.utc(2026, 12, 31, 16) do
      assert_web_calendar("2027-01-01", "January 2027")
      assert_api_month(token, "2026-12-01")
    end
  end

  private
    def login(zone, password: "password")
      post login_user_path, params: { email: @user.email_address, password: password, time_zone: zone }, as: :json
    end

    def assert_web_calendar(date, month)
      get users_budget_path(@plan.public_id)
      assert_response :success
      assert_select "section[aria-label=?]", "Budget for #{month}"
      get new_users_budget_account_transaction_path(@plan.public_id, @account.public_id)
      assert_response :success
      assert_select "#transaction_date[value=?]", date
      assert_equal "UTC", Time.zone.name
    end

    def assert_api_month(token, month)
      get "/v1/plans/#{@plan.public_id}/months/current", headers: { "Authorization" => "Bearer #{token}" }
      assert_response :success
      assert_equal month, response.parsed_body.dig("data", "month", "month")
    end
end
