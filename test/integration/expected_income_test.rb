require "test_helper"

# #413 Expected Income in "Cost to Be Me". Synthetic data only.
# [reference] fixtures/undocumented/expected_income/: current month only, one
# value per plan (the recorded write has no month), saving 2,500.00 shows
# "Expected Income $2,500.00" and "Edit your income", an empty field and 0 bring
# back "Enter your expected income", and nothing else changes.
# [engineering] expressions are read like the Assigned field; negative and
# unreadable text are refused with a message and save nothing.
class ExpectedIncomeTest < ActionDispatch::IntegrationTest
  setup do
    travel_to Time.utc(2026, 12, 15, 12)
    @user = User.create!(email_address: "income@example.com", password: "password123")
    @token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Income plan")
    @account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 500_000 })
    group = @plan.category_groups.create!(name: "Needs")
    @groceries = group.categories.create!(budget: @plan, name: "Groceries")
    MonthAssignment.set!(budget: @plan, category: @groceries, month: Date.current.beginning_of_month, amount: 40_000, user: @user)
    MonthlyTarget.set!(@groceries, 12_000, month: Date.current.beginning_of_month)
  end

  teardown { travel_back }

  def save_income(text, **extra) = patch(users_budget_expected_income_path(@plan.public_id), params: { expected_income: { amount: text } }.merge(extra))

  def stored = Budget.uncached { Budget.find(@plan.id).expected_income }

  def undo_step = post(users_budget_undo_path(@plan.public_id), headers: { "X-Turbo-Request-Id" => "t#{SecureRandom.hex(3)}" })

  def redo_step = post(users_budget_redo_path(@plan.public_id), headers: { "X-Turbo-Request-Id" => "t#{SecureRandom.hex(3)}" })

  def money_state
    ready = PlanFigures.build(@plan, PlanGrid.build(@plan, show_hidden: true).first)[:ready_to_assign]
    [ ready, MonthCategory.order(:id).pluck(:category_id, :month, :budgeted, :activity), Account.order(:id).pluck(:id, :balance, :cleared_balance), Transaction.order(:id).pluck(:id, :amount, :category_id) ]
  end

  test "[reference] the current month shows the button and no value before anything is saved" do
    get users_budget_path(@plan.public_id)
    assert_select ".shell-panel-title", "Cost to Be Me"
    assert_select "#expected-income summary", "Enter your expected income"
    assert_select ".shell-panel-row dt", text: "Expected Income", count: 0
    assert_select "#expected-income input[name='expected_income[amount]'][value='0.00']"
    assert_select "#expected-income button[type=submit]", "Save"
    assert_select "#expected-income button", "Cancel"
  end

  test "[reference] saving 2,500.00 shows it with Edit your income, survives a reload and changes no money" do
    before = money_state
    save_income("2,500.00")
    assert_redirected_to users_budget_path(@plan.public_id)
    assert_equal 2_500_000, stored
    follow_redirect!
    assert_select ".shell-panel-row", text: /Expected Income\s*\$2,500\.00/
    assert_select "#expected-income summary", "Edit your income"
    assert_select "#expected-income input[name='expected_income[amount]'][value='2500.00']"
    get users_budget_path(@plan.public_id)
    assert_select ".shell-panel-row", text: /Expected Income\s*\$2,500\.00/
    assert_equal before, money_state
  end

  test "[reference] changing the value works and an empty field or 0 bring back Enter your expected income" do
    save_income("2500")
    save_income("1,800.00")
    assert_equal 1_800_000, stored
    save_income("")
    assert_equal 0, stored
    get users_budget_path(@plan.public_id)
    assert_select "#expected-income summary", "Enter your expected income"
    assert_select ".shell-panel-row dt", text: "Expected Income", count: 0
    save_income("900")
    save_income("0")
    assert_equal 0, stored
  end

  test "[engineering] expressions and a dollar sign are read like the Assigned field" do
    save_income("$2500+300")
    assert_equal 2_800_000, stored
    save_income("(100+50)*2")
    assert_equal 300_000, stored
  end

  test "[engineering] negative, text, three decimals and a very large number are refused, keep the typed text and save nothing" do
    save_income("2500")
    knowledge = @plan.reload.knowledge
    { "-5" => "Enter 0.00 or more", "abc" => "Use numbers", "1.234" => "at most 2 decimal", "99999999999999" => "too large", "5-9" => "Enter 0.00 or more" }.each do |text, message|
      assert_no_difference -> { UndoStep.count } do
        save_income(text)
      end
      assert_redirected_to users_budget_path(@plan.public_id)
      assert_equal 2_500_000, stored, text
      follow_redirect!
      assert_select "#expected-income[open]"
      assert_select "#expected-income input[name='expected_income[amount]'][value=?][aria-invalid=true]", text
      assert_select "#expected-income .field__error", text: /#{Regexp.escape(message)}.*\. Nothing was changed\./
    end
    assert_equal knowledge, @plan.reload.knowledge
    get users_budget_path(@plan.public_id)
    assert_select "#expected-income[open]", count: 0
  end

  test "[engineering] a refused value keeps the Undo history of the page" do
    save_income("2500")
    save_income("abc")
    follow_redirect!
    assert_select "form[action=?] button:not([disabled])", users_budget_undo_path(@plan.public_id), text: "Undo"
  end

  test "[engineering] saving the value it already has writes nothing and records no Undo step" do
    save_income("2500")
    assert_equal 1, UndoStep.count
    assert_no_difference -> { UndoStep.count } do
      save_income("2,500.00")
      save_income("2000+500")
    end
    save_income("0")
    assert_equal 2, UndoStep.count
    assert_no_difference -> { UndoStep.count } do
      save_income("")
    end
  end

  test "[engineering] Undo and Redo are one step each, kind expected_income, and name it" do
    save_income("2500")
    save_income("1800")
    assert_equal %w[expected_income expected_income], UndoStep.order(:position).pluck(:kind)
    undo_step
    assert_equal "Undid the expected income.", flash[:undo_status]
    assert_equal 2_500_000, stored
    undo_step
    assert_equal 0, stored
    redo_step
    assert_equal "Redid the expected income.", flash[:undo_status]
    assert_equal 2_500_000, stored
  end

  test "[engineering] Undo is refused when the value was changed elsewhere after the step" do
    save_income("2500")
    @plan.update_columns(expected_income: 7_000)
    undo_step
    assert_equal "Nothing was changed: the expected income was changed after that step, so it cannot be applied safely.", flash[:undo_status]
    assert_equal 7_000, stored
    assert_equal [ false ], UndoStep.pluck(:undone)
  end

  test "[engineering] a step from December is still valid in January" do
    save_income("2500")
    travel_to Time.utc(2027, 1, 3, 12)
    undo_step
    assert_equal "Undid the expected income.", flash[:undo_status]
    assert_equal 0, stored
    get users_budget_path(@plan.public_id)
    assert_select "#expected-income summary", "Enter your expected income"
  end

  test "[inferred] the value carries into the next month, shown the same on its plan page" do
    save_income("2500")
    travel_to Time.utc(2027, 1, 3, 12)
    get users_budget_path(@plan.public_id)
    assert_select ".shell-panel-row", text: /Expected Income\s*\$2,500\.00/
  end

  test "[reference] past and next month pages show no Cost to Be Me block" do
    save_income("2500")
    get users_budget_path(@plan.public_id, month: "2027-01")
    assert_response :success
    assert_select "#expected-income", count: 0
    assert_select ".shell-panel-title", text: "Cost to Be Me", count: 0
    assert_no_match(/Enter your expected income|Edit your income/, response.body)
    @plan.category_groups.first.categories.first.month_categories.create!(month: Date.new(2026, 11, 1), budgeted: 1_000)
    get users_budget_path(@plan.public_id, month: "2026-11")
    assert_response :success
    assert_select "#expected-income", count: 0
    assert_select ".shell-panel-title", text: "Cost to Be Me", count: 0
  end

  test "[engineering] where the block shows dashes there is no button" do
    patch assign_users_budget_category_path(@plan.public_id, @groceries.public_id), params: { assigned: { amount: "10+" } }
    assert_response :unprocessable_entity
    assert_select ".shell-panel-title", "Cost to Be Me"
    assert_select "#expected-income", count: 0
  end

  test "[engineering] the editor returns to the page it came from, and only to this plan's pages" do
    save_income("100", return_to: "#{users_budget_path(@plan.public_id)}?hidden=1")
    assert_redirected_to "#{users_budget_path(@plan.public_id)}?hidden=1"
    save_income("200", return_to: "https://evil.example/x")
    assert_redirected_to users_budget_path(@plan.public_id)
    save_income("300", return_to: "//evil.example/x")
    assert_redirected_to users_budget_path(@plan.public_id)
    assert_equal 300_000, stored
  end

  test "[engineering] another user's plan is a 404 and nothing is written" do
    other = PlanLifecycle.create_plan(User.create!(email_address: "other-income@example.com", password: "password123"), name: "Not yours")
    patch users_budget_expected_income_path(other.public_id), params: { expected_income: { amount: "5" } }
    assert_response :not_found
    assert_equal 0, other.reload.expected_income
  end

  test "[engineering] missing, malformed and symbol-only amounts do not clear saved income or add Undo" do
    save_income("2500")
    original = money_state
    [ {}, { expected_income: "oops" }, { expected_income: { unrelated: "1" } },
      { expected_income: { amount: [ "1" ] } }, { expected_income: { amount: "$" } } ].each do |payload|
      assert_no_difference -> { UndoStep.count } do
        patch users_budget_expected_income_path(@plan.public_id), params: payload
      end
      assert_equal 2_500_000, stored
      follow_redirect!
      assert_select "#expected-income .field__error", text: /Nothing was changed/
    end
    assert_equal original, money_state
    save_income("")
    assert_equal 0, stored
  end

  test "[documented] Fresh Start copies the value to the new plan, and the original keeps it" do
    save_income("2500")
    fresh = PlanLifecycle.fresh_start(@plan.reload)
    assert_equal 2_500_000, fresh.expected_income
    assert_equal 2_500_000, @plan.reload.expected_income
    fresh.update_columns(expected_income: 5)
    assert_equal 2_500_000, @plan.reload.expected_income
  end

  test "[engineering] Fresh Start copies the latest saved amount, not what was read earlier" do
    save_income("2500")
    stale = Budget.find(@plan.id)
    save_income("1800")
    fresh = PlanLifecycle.fresh_start(stale)
    assert_equal 1_800_000, fresh.reload.expected_income
    assert_equal 1_800_000, stored
  end

  test "[engineering] the plan's knowledge and a v1 delta do not change" do
    headers = { "Authorization" => "Bearer #{@token}" }
    get "/v1/plans/#{@plan.public_id}", headers: headers
    knowledge = response.parsed_body.dig("data", "server_knowledge")
    plan_knowledge = @plan.reload.knowledge
    save_income("2500")
    assert_equal plan_knowledge, @plan.reload.knowledge
    { "months" => "months", "categories" => "category_groups", "accounts" => "accounts", "transactions" => "transactions" }.each do |path, key|
      get "/v1/plans/#{@plan.public_id}/#{path}?last_knowledge_of_server=#{knowledge}", headers: headers
      assert_response :success
      assert_empty response.parsed_body.dig("data", key), path
      assert_equal knowledge, response.parsed_body.dig("data", "server_knowledge"), path
    end
    get "/v1/plans/#{@plan.public_id}", headers: headers
    assert_not_includes response.parsed_body.dig("data", "plan").keys, "expected_income"
  end

  test "[engineering] the plan page runs the same queries with or without a saved value" do
    count = lambda do
      queries = 0
      callback = ->(*, payload) { queries += 1 unless %w[SCHEMA TRANSACTION].include?(payload[:name]) || payload[:cached] }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") { get users_budget_path(@plan.public_id) }
      queries
    end
    get users_budget_path(@plan.public_id)
    count.call
    without = count.call
    @plan.update_columns(expected_income: 2_500_000)
    assert_equal without, count.call
  end
end
