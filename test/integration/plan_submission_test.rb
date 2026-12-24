require "test_helper"

class PlanSubmissionTest < ActionDispatch::IntegrationTest
  setup do
    @owner = users(:one)
    sign_in_as(@owner)
    @source = PlanLifecycle.create_plan(@owner, name: "Family")
    @fresh = fresh_start_users_budget_path(@source.public_id)
  end

  [ :create, :fresh_start ].each do |action|
    test "#{action} retries open the same result and a new form is an independent action" do
      path = action == :create ? users_budgets_path : @fresh
      token = intent(action)
      assert_no_difference [ "Budget.count", "PlanSubmission.count" ] do
        submit(path, token, "  ")
        assert_response :unprocessable_entity
      end

      assert_difference [ "Budget.count", "PlanSubmission.count" ], 1 do
        submit(path, token)
      end
      result = @owner.budgets.find_by!(name: "New")
      assert_redirected_to users_budget_path(result.public_id)
      assert_match(/Family \(archived /, @source.reload.name) if action == :fresh_start

      result.update!(name: "Renamed")
      @source.update!(name: "Restored")
      assert_no_difference [ "Budget.count", "PlanSubmission.count", "Category.count", -> { @owner.reload.server_knowledge } ] do
        submit(path, token)
        assert_redirected_to users_budget_path(result.public_id)
        submit(path, token, "Different")
        assert_response :conflict
      end
      assert_equal "Restored", @source.reload.name
      assert_equal "Renamed", result.reload.name

      result.update!(deleted: true)
      assert_no_difference "Budget.count" do
        submit(path, token)
        assert_response :not_found
      end
      @source.update!(name: PlanLifecycle.archived_name("Family"))
      2.times do
        another = intent(action)
        assert_not_equal token, another
        assert_difference "Budget.count" do
          submit(path, another)
          assert_response :redirect
        end
      end
      assert_equal 2, @owner.budgets.where(name: "New").count
    end
  end

  test "invalid or misplaced intents cannot be used as legacy submissions" do
    another = @owner.budgets.create!(name: "Other")
    create = intent(:create)
    fresh = intent(:fresh_start)
    assert_no_difference [ "Budget.count", "PlanSubmission.count" ] do
      [ fresh, "", [ create ], create + "broken" ].each do |token|
        submit(users_budgets_path, token)
        assert_response :conflict
      end
      submit(@fresh, create)
      assert_response :conflict
      submit(fresh_start_users_budget_path(another.public_id), fresh)
      assert_response :conflict
      sign_in_as(users(:two))
      submit(users_budgets_path, create)
      assert_response :conflict
      submit(@fresh, fresh)
      assert_response :not_found
    end
  end

  test "failed carry rolls back the receipt and allows retry" do
    account = @source.accounts.create!(name: "Old", type: "cash")
    @source.scheduled_transactions.create!(account: account, date_first: Date.current,
      date_next: Date.current, frequency: "monthly", amount: -1000)
    account.update!(deleted: true)
    token = intent(:fresh_start)
    assert_no_difference [ "Budget.count", "PlanSubmission.count" ] do
      submit(@fresh, token)
      assert_response :unprocessable_entity
    end
    assert_equal "Family", @source.reload.name
    account.update!(deleted: false)
    assert_difference [ "Budget.count", "PlanSubmission.count" ] do
      submit(@fresh, token)
      assert_response :redirect
    end
  end

  test "a failure after copying rolls back the archive, children and receipt" do
    token = intent(:fresh_start)
    assert_no_difference [ "Budget.count", "Category.count", "PlanSubmission.count" ] do
      assert_raises(RuntimeError) do
        PlanSubmission.submit(@owner, token: token, name: "New", source: @source) do |source|
          PlanLifecycle.fresh_start(source, name: "New")
          raise "failure after copy"
        end
      end
    end
    assert_equal "Family", @source.reload.name
    submit(@fresh, token)
    assert_response :redirect
  end

  test "a previously successful receipt cannot bypass source or result ownership" do
    token = intent(:fresh_start)
    submit(@fresh, token)
    result = @owner.budgets.find_by!(name: "New")
    result.update!(user: users(:two))
    assert_no_difference "Budget.count" do
      submit(@fresh, token)
      assert_response :not_found
      @source.update!(deleted: true)
      submit(@fresh, token)
      assert_response :not_found
    end
  end

  test "legacy submissions without a token remain independent" do
    [ users_budgets_path, @fresh ].each do |path|
      assert_no_difference "PlanSubmission.count" do
        assert_difference "Budget.count", 2 do
          2.times { post path, params: { budget: { name: "New" } } }
        end
      end
    end
  end

  private
    def intent(action)
      get action == :create ? users_budgets_path : settings_users_budget_path(@source.public_id)
      assert_response :success
      css_select("input[name=plan_intent]").sole["value"]
    end

    def submit(path, token, name = "New")
      post path, params: { plan_intent: token, budget: { name: name } }
    end
end
