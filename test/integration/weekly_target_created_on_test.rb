require "test_helper"

# Weekly and dated target needs (#401). Figures for 200 a week by Saturday
# created on Dec 14, 2026 are [reference]
# (fixtures/undocumented/targets/create_target/weekly_saturday_200.json and
# edit_target/change_amount_to_100.json). Synthetic data.
class WeeklyTargetCreatedOnTest < ActionDispatch::IntegrationTest
  TURBO = { "X-Turbo-Request-Id" => "t1" }.freeze
  DEC = Date.new(2026, 12, 1)
  JAN = Date.new(2027, 1, 1)
  FEB = Date.new(2027, 2, 1)

  setup do
    travel_to Date.new(2026, 12, 14)
    @user = User.create!(email_address: "created-on@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Created-on plan")
    @budget.categories.where(internal: false, payment_account_id: nil).update_all(deleted: true)
    group = @budget.category_groups.create!(name: "Everyday")
    @cat = group.categories.create!(budget: @budget, name: "Vacation")
    account = @budget.accounts.create!(name: "Checking", type: "checking", balance: 0)
    inflow = @budget.categories.find_by!(internal: true, name: "Inflow: Ready to Assign")
    @budget.transactions.create!(account: account, date: Date.current, amount: 5_000_000, category: inflow).apply_amounts!(1)
  end

  def path(action) = send("#{action}_users_budget_category_path", @budget.public_id, @cat.public_id)
  def save(params) = patch(path(:target_update), params: { target: params }, headers: TURBO)
  def weekly(amount = "200") = save(amount: amount, cadence: "weekly", weekday: "6")
  def need(month = DEC) = MonthlyTarget.auto_need(@cat.reload, month)
  def created_on = @cat.reload.goal_created_on
  def undo = post(users_budget_undo_path(@budget.public_id), headers: TURBO)
  def redo_step = post(users_budget_redo_path(@budget.public_id), headers: TURBO)

  test "[reference] created Dec 14: 400 in December, 1,000 in January, 800 in February" do
    weekly
    assert_equal Date.new(2026, 12, 14), created_on
    assert_equal [ 400_000, 1_000_000, 800_000 ], [ DEC, JAN, FEB ].map { |month| need(month) }
  end

  test "[reference] changing the amount resets the date to the first of the month: 100 a week needs 400" do
    weekly
    weekly("100")
    assert_equal DEC, created_on
    assert_equal 400_000, need
  end

  test "[engineering] a save that changes nothing keeps the date" do
    weekly
    weekly
    assert_equal Date.new(2026, 12, 14), created_on
  end

  test "[engineering] switching a monthly target to weekly is an edit" do
    save(amount: "150")
    assert_equal DEC, created_on
    weekly
    assert_equal DEC, created_on
    assert_equal 800_000, need
  end

  test "[engineering] a row with no date counts every due weekday" do
    @cat.update!(goal_type: "NEED", goal_cadence: 2, goal_cadence_frequency: 1, goal_day: 6, goal_target: 200_000)
    assert_equal 800_000, need
  end

  test "[inferred] one due weekday left in the month needs one week's amount: 10 needs 10, 120 needs 120" do
    travel_to Date.new(2026, 12, 21)
    weekly("10")
    assert_equal 10_000, need
    MonthlyTarget.clear!(@cat)
    weekly("120")
    assert_equal 120_000, need
  end

  test "[engineering] a weekly target without a day keeps one week's amount" do
    @cat.update!(goal_type: "NEED", goal_cadence: 2, goal_cadence_frequency: 1, goal_target: 10_000)
    assert_equal 10_000, need
  end

  test "[engineering] deleting clears the date" do
    weekly
    delete path(:target_destroy), headers: TURBO
    assert_nil created_on
  end

  test "[reference] Auto-Assign assigns 400, and a second run assigns nothing" do
    weekly
    plan = AutoAssign.build(@budget, "underfunded")
    assert_equal [ [ @cat.id, 400_000 ] ], plan.lines.map { |line| [ line.category.id, line.delta ] }
    AutoAssign.apply!(budget: @budget, kind: "underfunded", user: @user, expected_digest: plan.digest)
    assert_equal 400_000, @cat.reload.month_category_for(DEC).budgeted
    assert_empty AutoAssign.build(@budget, "underfunded").lines
    assert_equal 0, need
  end

  test "the target page, the grid row, the Underfunded filter and total, and Auto-Assign agree" do
    weekly
    MonthAssignment.set!(budget: @budget, category: @cat, month: DEC, amount: 100_000, user: @user)
    get path(:target)
    assert_select "p", text: "Target: $200.00 every Saturday. December 2026 has 2 Saturdays from December 14 (19 and 26): $400.00 needed this month, assigned $100.00. $300.00 more needed this month."
    get users_budget_path(@budget.public_id)
    assert_select ".budget-grid__need-text", text: "$300.00 more needed this month"
    grid, = PlanGrid.build(@budget)
    assert_equal [ @cat.id ], PlanGrid.filter(grid, "underfunded", month: DEC).first.flat_map { |entry| entry[:rows].map { |row| row[:category].id } }
    assert_equal 300_000, AutoAssign.underfunded_total(@budget, month: DEC)
    assert_equal 300_000, AutoAssign.underfunded_total(@budget, month: DEC, grid: grid)
    assert_equal 300_000, AutoAssign.build(@budget, "underfunded").needed
  end

  test "[reference for yearly, inferred for dated] 200 over three months needs 66.67, shown the same everywhere" do
    @cat.update!(goal_type: "NEED", goal_target: 200_000, goal_target_date: FEB)
    assert_equal 66_670, need
    get path(:target)
    assert_select "p", text: /December 2026: funded \$0\.00, to go \$200\.00\..*Assign \$66\.67 this month to stay on track\./m
    get users_budget_path(@budget.public_id)
    assert_select ".budget-grid__need-text", text: "$66.67 more needed this month"
    assert_equal 66_670, AutoAssign.build(@budget, "underfunded").needed
  end

  test "[engineering] weekly and dated needs are whole cents even with finer API amounts" do
    @cat.update!(goal_type: "NEED", goal_target: 200_000, goal_target_date: FEB)
    MonthAssignment.set!(budget: @budget, category: @cat, month: DEC, amount: 1_005, user: @user)
    assert_equal 65_670, need
    @cat.update!(goal_target_date: nil, goal_cadence: 2, goal_cadence_frequency: 1, goal_target: 10_001)
    assert_equal 9_000, need
  end

  test "Undo and Redo of create, edit and delete restore the date" do
    weekly
    travel_to Date.new(2026, 12, 16)
    weekly("100")
    delete path(:target_destroy), headers: TURBO
    assert_nil created_on

    undo # delete
    assert_equal DEC, created_on
    undo # edit
    assert_equal Date.new(2026, 12, 14), created_on
    undo # create
    assert_nil created_on
    assert_nil @cat.reload.goal_type

    redo_step
    assert_equal Date.new(2026, 12, 14), created_on
    redo_step
    assert_equal DEC, created_on
    redo_step
    assert_nil created_on
  end

  test "[engineering] an Undo step saved before the date existed still undoes and redoes" do
    weekly
    step = UndoStep.order(:id).last
    before, after = [ step.before, step.after ].map(&:deep_dup)
    [ before, after ].each { |image| image["target"]["cat"].each_value { |fields| fields.delete("goal_created_on") } }
    step.update!(before_json: before.to_json, after_json: after.to_json)
    undo
    assert_equal "Undid the target change.", flash[:undo_status]
    assert_nil @cat.reload.goal_type
    redo_step
    assert_equal "Redid the target change.", flash[:undo_status]
    assert_equal 200_000, @cat.reload.goal_target
  end

  test "Fresh Start copies the date" do
    weekly
    fresh = PlanLifecycle.fresh_start(@budget)
    assert_equal Date.new(2026, 12, 14), fresh.categories.not_deleted.find_by!(name: "Vacation").goal_created_on
  end

  test "the v1 API follows the same rule on create, edit and delete" do
    token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    headers = { "Authorization" => "Bearer #{token}" }
    base = "/v1/plans/#{@budget.public_id}/categories"
    post base, params: { category: { name: "Trips", category_group_id: @cat.category_group.public_id, goal_target: 200_000, goal_frequency: "weekly" } }, headers: headers, as: :json
    assert_response :created
    created = @budget.categories.find_by!(public_id: response.parsed_body.dig("data", "category", "id"))
    assert_equal Date.new(2026, 12, 14), created.goal_created_on

    travel_to Date.new(2026, 12, 16)
    patch "#{base}/#{created.public_id}", params: { category: { name: "Trip" } }, headers: headers, as: :json
    assert_equal Date.new(2026, 12, 14), created.reload.goal_created_on
    patch "#{base}/#{created.public_id}", params: { category: { goal_target: 100_000 } }, headers: headers, as: :json
    assert_response :success
    assert_equal DEC, created.reload.goal_created_on
    patch "#{base}/#{created.public_id}", params: { category: { goal_target: nil } }, headers: headers, as: :json
    assert_nil created.reload.goal_created_on
  end
end
