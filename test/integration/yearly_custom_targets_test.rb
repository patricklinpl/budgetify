require "test_helper"

# Yearly and custom targets (#412). Vectors are [reference]
# (fixtures/undocumented/targets/*), app date Dec 14, 2026; synthetic data.
class YearlyCustomTargetsTest < ActionDispatch::IntegrationTest
  TURBO = { "X-Turbo-Request-Id" => "t1" }.freeze
  DEC = Date.new(2026, 12, 1)
  JAN = Date.new(2027, 1, 1)
  FEB = Date.new(2027, 2, 1)
  FIELDS = %w[goal_type goal_cadence goal_cadence_frequency goal_target_date goal_needs_whole_amount goal_target goal_day].freeze

  setup do
    travel_to Date.new(2026, 12, 14)
    @user = User.create!(email_address: "yearly@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Yearly plan")
    @budget.categories.where(internal: false, payment_account_id: nil).update_all(deleted: true)
    @cat = @budget.category_groups.create!(name: "Everyday").categories.create!(budget: @budget, name: "Vacation")
    @account = Account.open!(budget: @budget, attributes: { "name" => "Checking", "type" => "checking", "balance" => 990_000 })
    @token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
  end

  teardown { Rails.cache.clear }

  def path(action) = send("#{action}_users_budget_category_path", @budget.public_id, @cat.public_id)
  def save(params) = patch(path(:target_update), params: { target: params }, headers: TURBO)
  def stored = @cat.reload.attributes.slice(*FIELDS)
  def need(month = DEC) = MonthlyTarget.auto_need(@cat.reload, month)
  def undo = post(users_budget_undo_path(@budget.public_id), headers: TURBO)
  def redo_step = post(users_budget_redo_path(@budget.public_id), headers: TURBO)

  def yearly(amount: "200", date: "2027-02-05", mode: "set_aside") = save(amount: amount, cadence: "yearly", yearly_date: date, yearly_mode: mode)
  def custom(mode, amount: "200", date: "2026-12-31", repeat: nil, **extra)
    params = { amount: amount, cadence: "custom", custom_mode: mode, custom_date: date }
    params.merge!(repeat: "1", repeat_interval: repeat.to_s) if repeat
    save(params.merge(extra))
  end

  # 56.79 assigned and 10.00 spent, as in view_target/have_balance_assigned_56_79_spent_10.
  def seed_assigned_and_spent
    MonthAssignment.set!(budget: @budget, category: @cat, month: DEC, amount: 56_790, user: @user)
    writer = TransactionWriter.new(@budget)
    writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601,
      "amount" => -10_000, "payee_name" => "Store", "category_id" => @cat.public_id, "cleared" => "cleared"))
  end

  def api_category(month: nil)
    get "/v1/plans/#{@budget.public_id}/categories/#{@cat.public_id}", headers: { "Authorization" => "Bearer #{@token}" }
    response.parsed_body.dig("data", "category")
  end

  def api_goal(row) = row.slice("goal_type", "goal_cadence", "goal_cadence_frequency", "goal_target_date", "goal_percentage_complete", "goal_months_to_budget", "goal_under_funded", "goal_overall_funded", "goal_overall_left")

  test "[reference] yearly 200 by Feb 5: 66.67 in December, 100.00 in January, 200.00 in February" do
    yearly
    assert_redirected_to path(:target)
    assert_equal({ "goal_type" => "NEED", "goal_cadence" => 13, "goal_cadence_frequency" => 1, "goal_target_date" => Date.new(2027, 2, 5), "goal_needs_whole_amount" => true, "goal_target" => 200_000, "goal_day" => nil }, stored)
    assert_equal [ 66_670, 100_000, 200_000 ], [ DEC, JAN, FEB ].map { |month| need(month) }
    get path(:target)
    assert_select "p strong", "Set Aside Another $200.00 Each Year By Feb 5 2027"
    assert_select "p", text: /Assign \$66\.67 this month to stay on track\./
    assert_select "p", text: /to go \$200\.00/
    get users_budget_path(@budget.public_id)
    assert_select ".budget-grid__need-text", text: "$66.67 more needed this month"
    assert_equal 66_670, AutoAssign.build(@budget, "underfunded").needed
    row = api_category
    assert_equal({ "goal_type" => "NEED", "goal_cadence" => 13, "goal_cadence_frequency" => 1, "goal_target_date" => "2027-02-05",
      "goal_percentage_complete" => 0, "goal_months_to_budget" => 3, "goal_under_funded" => 66_670, "goal_overall_funded" => 0, "goal_overall_left" => 200_000 }, api_goal(row))
  end

  test "[inferred] yearly refill up to stores needs_whole_amount false and is titled Refill" do
    yearly(mode: "refill")
    assert_equal false, stored["goal_needs_whole_amount"]
    get path(:target)
    assert_select "p strong", "Refill Up to $200.00 Each Year By Feb 5 2027"
  end

  test "[reference] have a balance of 200, no date: nothing needed, 200.00 to go, 0%" do
    custom("balance", date: nil)
    assert_equal({ "goal_type" => "TB", "goal_cadence" => nil, "goal_cadence_frequency" => nil, "goal_target_date" => nil, "goal_needs_whole_amount" => nil, "goal_target" => 200_000, "goal_day" => nil }, stored)
    assert_equal 0, need
    get path(:target)
    assert_select "p strong", "Have a Balance of $200.00 Eventually"
    assert_select "p", text: /current \$0\.00, to go \$200\.00\. 0% complete/
    get users_budget_path(@budget.public_id)
    assert_select ".budget-grid__need-text", text: "$200.00 needed eventually"
    assert_equal 0, AutoAssign.build(@budget, "underfunded").needed
    assert_equal({ "goal_percentage_complete" => 0, "goal_under_funded" => 0, "goal_overall_funded" => 0, "goal_overall_left" => 200_000, "goal_months_to_budget" => nil }, api_goal(api_category).slice("goal_percentage_complete", "goal_under_funded", "goal_overall_funded", "goal_overall_left", "goal_months_to_budget"))
  end

  test "[reference] have a balance with 56.79 assigned and 10.00 spent: 46.79, 153.21, 23%" do
    custom("balance", date: nil)
    seed_assigned_and_spent
    @cat.reload
    assert_equal [ 46_790, 153_210, 23 ], [ MonthlyTarget.funded(@cat, DEC), MonthlyTarget.to_go(@cat, DEC), MonthlyTarget.percent(@cat, DEC) ]
    assert_equal 0, need
    get path(:target)
    assert_select "p", text: /current \$46\.79, to go \$153\.21\. 23% complete/
    get users_budget_path(@budget.public_id)
    assert_select ".budget-grid__need-text", text: "$153.21 more needed eventually"
    assert_equal 0, AutoAssign.build(@budget, "underfunded").needed
    row = api_category
    # [reference, edit_target/custom_switch_to_have_balance] funded is carried plus Assigned.
    assert_equal [ 23, 0, 56_790, 153_210 ], row.values_at("goal_percentage_complete", "goal_under_funded", "goal_overall_funded", "goal_overall_left")
  end

  test "[reference] fill up to 200 by Dec 31 with the same state: funded 56.79, to go 143.21, 28%" do
    custom("balance", date: nil)
    seed_assigned_and_spent
    custom("fill_up")
    assert_equal({ "goal_type" => "NEED", "goal_cadence" => 0, "goal_cadence_frequency" => nil, "goal_target_date" => Date.new(2026, 12, 31), "goal_needs_whole_amount" => false, "goal_target" => 200_000, "goal_day" => nil }, stored)
    @cat.reload
    assert_equal [ 56_790, 143_210, 28, 143_210 ], [ MonthlyTarget.funded(@cat, DEC), MonthlyTarget.to_go(@cat, DEC), MonthlyTarget.percent(@cat, DEC), need ]
    get path(:target)
    assert_select "p strong", "Fill Up to $200.00 By Dec 31 2026"
    assert_select "p", text: /funded \$56\.79, to go \$143\.21\. 28% funded\. Assign \$143\.21 more this month\./
    assert_equal [ 28, 1, 143_210, 56_790, 143_210 ], api_category.values_at("goal_percentage_complete", "goal_months_to_budget", "goal_under_funded", "goal_overall_funded", "goal_overall_left")
  end

  test "[reference] repeat every 2 months titles Refill Up to; switching to Have a balance clears and back starts at January 1" do
    custom("fill_up")
    custom("fill_up", repeat: 2)
    assert_equal [ "NEED", 1, 2, false ], stored.values_at("goal_type", "goal_cadence", "goal_cadence_frequency", "goal_needs_whole_amount")
    get path(:target)
    assert_select "p strong", "Refill Up to $200.00 Every 2 Months By Dec 31 2026"
    save(amount: "200", cadence: "custom", custom_mode: "balance", custom_date: "2026-12-31")
    assert_equal({ "goal_type" => "TB", "goal_cadence" => nil, "goal_cadence_frequency" => nil, "goal_target_date" => nil, "goal_needs_whole_amount" => nil, "goal_target" => 200_000, "goal_day" => nil }, stored)
    get path(:target)
    assert_select "input#target_custom_date[value='2027-01-01']"
    assert_select "input[name='target[repeat]'][checked]", count: 0
    assert_select "input[name='target[custom_has_date]'][checked]", count: 0
    assert_select "input#target_yearly_date[value='2027-01-01']"
  end

  test "[reference] every 2 months by Dec 31 viewed in January: next due Feb 28 2027 and 100.00, display only" do
    custom("fill_up", repeat: 2)
    @cat.reload
    preview = MonthlyTarget.repeat_preview(@cat, month: JAN, assigned: 0)
    assert_equal [ 100_000, Date.new(2027, 2, 28) ], [ preview[:need], preview[:due] ]
    assert_nil MonthlyTarget.repeat_preview(@cat, month: FEB, assigned: 0), "only the first repeat, in next month's preview"
    assert_no_difference [ "MonthCategory.count", "MoneyMovement.count" ] do
      get users_budget_path(@budget.public_id, month: "2027-01")
      assert_response :success
      assert_select "[data-snapshot-category='#{@cat.public_id}'] .budget-grid__need-text", text: /\$100\.00 needed by Feb 28 2027/
    end
    assert_equal 0, need(JAN), "nothing is written or guessed for the period"
    assert_equal Date.new(2026, 12, 31), @cat.reload.goal_target_date
  end

  test "[reference] a one-time date in the past is saved with 0.00 to go, also when editing; repeating and yearly are refused" do
    custom("set_aside", amount: "50", date: "2020-01-01")
    assert_redirected_to path(:target)
    assert_equal [ "NEED", 0, true, Date.new(2020, 1, 1) ], stored.values_at("goal_type", "goal_cadence", "goal_needs_whole_amount", "goal_target_date")
    MonthAssignment.set!(budget: @budget, category: @cat, month: DEC, amount: 56_790, user: @user)
    assert_equal [ 0, 0 ], [ MonthlyTarget.to_go(@cat, DEC), need ]
    custom("fill_up", amount: "60", date: "2019-01-01")
    assert_redirected_to path(:target)
    assert_equal 0, need
    before = stored
    custom("set_aside", date: "2020-01-01", repeat: 2)
    assert_response :unprocessable_entity
    assert_select "[role=alert]", text: /Choose today or a later date/
    yearly(date: "2026-12-13")
    assert_response :unprocessable_entity
    assert_select "[role=alert]", text: /Choose today or a later date/
    assert_equal before, stored
  end

  test "[engineering] set aside every N months, and the custom set aside in the due month" do
    custom("set_aside", repeat: 3, date: "2027-02-28")
    assert_equal [ 1, 3, true ], stored.values_at("goal_cadence", "goal_cadence_frequency", "goal_needs_whole_amount")
    assert_equal 66_670, need
    get path(:target)
    assert_select "p strong", "Set Aside Another $200.00 Every 3 Months By Feb 28 2027"
  end

  test "money carried in, spending and a snoozed month" do
    yearly(date: "2027-02-05")
    MonthAssignment.set!(budget: @budget, category: @cat, month: DEC, amount: 66_670, user: @user)
    assert_equal 0, need
    assert_equal 66_670, MonthlyTarget.funded(@cat, DEC)
    assert_equal 66_670, need(JAN), "(200.00 - 66.67 carried) over two months"
    @cat.month_category_for(DEC).update!(snoozed: true)
    MonthAssignment.set!(budget: @budget, category: @cat, month: DEC, amount: 0, user: @user)
    assert_equal 0, need, "a snoozed month needs nothing"
    @cat.month_category_for(DEC).update!(snoozed: false)
    assert_equal 66_670, need
  end

  test "amounts that do not divide evenly are whole cents" do
    yearly(amount: "100", date: "2027-02-05")
    assert_equal 33_340, need
    assert_equal 0, need % 10
    @cat.update!(goal_target: 100_001, goal_type: "NEED")
    assert_equal 0, need % 10
  end

  test "the last day of February" do
    travel_to Date.new(2027, 1, 14) do
      yearly(date: "2027-02-28")
      assert_equal [ 100_000, 200_000 ], [ JAN, FEB ].map { |month| need(month) }
      assert_equal Date.new(2027, 2, 28), @cat.reload.goal_target_date
    end
  end

  test "create, edit, delete, Undo and Redo for each type, and from each type to each other" do
    makers = {
      "monthly" => -> { save(amount: "75", cadence: "monthly") },
      "monthly_refill" => -> { save(amount: "75", cadence: "monthly", mode: "refill") },
      "weekly" => -> { save(amount: "75", cadence: "weekly", weekday: "6") },
      "yearly" => -> { yearly },
      "yearly_refill" => -> { yearly(mode: "refill") },
      "set_aside" => -> { custom("set_aside") },
      "fill_up" => -> { custom("fill_up") },
      "repeat_set_aside" => -> { custom("set_aside", repeat: 2) },
      "repeat_fill_up" => -> { custom("fill_up", repeat: 2) },
      "balance" => -> { custom("balance", date: nil) },
      "balance_dated" => -> { custom("balance", date: "2027-02-05", has_date: "1", custom_has_date: "1") }
    }
    makers.each do |from, make_from|
      makers.each do |to, make_to|
        next if from == to

        @cat.update!(goal_type: nil, goal_target: nil, goal_target_date: nil, goal_cadence: nil, goal_cadence_frequency: nil, goal_day: nil, goal_needs_whole_amount: nil, goal_created_on: nil)
        make_from.call
        assert_response :redirect, "#{from} create"
        first = stored
        make_to.call
        assert_response :redirect, "#{from} -> #{to}"
        second = stored
        if %w[weekly monthly].include?(to) && !(from == "monthly_refill" && to == "monthly")
          assert_nil second["goal_needs_whole_amount"], "#{from} -> #{to}"
        end
        refute_equal first, second, "#{from} -> #{to} changed the target"
        undo
        assert_equal first, stored, "undo #{from} -> #{to}"
        redo_step
        assert_equal second, stored, "redo #{from} -> #{to}"
      end
    end
    delete path(:target_destroy), headers: TURBO
    assert_nil @cat.reload.goal_type
    assert_nil @cat.goal_created_on
    undo
    assert_not_nil @cat.reload.goal_type
  end

  test "a loan-paired category keeps only its debt target" do
    assert_raises(MonthlyTarget::Refused) do
      @cat.define_singleton_method(:loan_paired?) { true }
      MonthlyTarget.set_yearly!(@cat, 200_000, date: Date.current + 30, month: DEC)
    end
  end

  test "a refused save keeps every typed value and choice, and the stored target" do
    custom("set_aside")
    before = stored
    save(amount: "321", cadence: "yearly", yearly_mode: "refill", yearly_date: "2026-02-30", custom_mode: "balance", custom_date: "2027-03-03", custom_has_date: "1", repeat: "1", repeat_interval: "7", weekday: "3", mode: "refill")
    assert_response :unprocessable_entity
    assert_equal before, stored
    assert_select "input[name='target[cadence]'][value=yearly][checked]"
    assert_select "input[name='target[yearly_mode]'][value=refill][checked]"
    assert_select "input#target_yearly_date[value='2026-02-30']"
    assert_select "input[name='target[custom_mode]'][value=balance][checked]"
    assert_select "input#target_custom_date[value='2027-03-03']"
    assert_select "input[name='target[custom_has_date]'][checked]"
    assert_select "input[name='target[repeat]'][checked]"
    assert_select "input#target_repeat_interval[value='7']"
    assert_select "select#target_weekday option[selected][value='3']"
    assert_select "input[name='target[mode]'][value=refill][checked]"
    assert_select "input#target_amount[value='321']"
    [ [ { amount: "0" }, /positive amount/ ], [ { yearly_mode: "x", yearly_date: "2027-02-05" }, /set aside another or refill/ ],
      [ { yearly_date: "" }, /valid date/ ], [ { yearly_date: "2026-12-13" }, /today or a later date/ ] ].each do |extra, message|
      save({ amount: "200", cadence: "yearly", yearly_mode: "set_aside", yearly_date: "2027-02-05" }.merge(extra))
      assert_response :unprocessable_entity
      assert_match message, response.body
      assert_equal before, stored
    end
    save(amount: "200", cadence: "custom", custom_mode: "balance", custom_has_date: "1", custom_date: "")
    assert_response :unprocessable_entity
    assert_equal before, stored
  end

  test "the server ignores fields of the other choices" do
    save(amount: "200", cadence: "monthly", mode: "set_aside", yearly_date: "garbage", custom_date: "garbage", repeat: "1", repeat_interval: "abc", weekday: "9", custom_mode: "other")
    assert_redirected_to path(:target)
    assert_equal [ 1, nil ], stored.values_at("goal_cadence", "goal_target_date")
  end

  test "a hidden category, a card purchase and a v1 PATCH show the same figures" do
    @cat.update!(hidden: true)
    yearly
    assert_equal 66_670, need
    @cat.update!(hidden: false)
    other = @budget.category_groups.first.categories.create!(budget: @budget, name: "Dated")
    patch "/v1/plans/#{@budget.public_id}/categories/#{other.public_id}", headers: { "Authorization" => "Bearer #{@token}" },
      params: { category: { goal_target: 200_000, goal_target_date: "2027-02-05" } }, as: :json
    assert_response :success
    row = response.parsed_body.dig("data", "category")
    assert_equal [ "NEED", 66_670, 0, 200_000, 3, 0 ], row.values_at("goal_type", "goal_under_funded", "goal_overall_funded", "goal_overall_left", "goal_months_to_budget", "goal_percentage_complete")
    assert_equal 66_670, MonthlyTarget.auto_need(other.reload, DEC)
  end

  test "[engineering] the grid row of a monthly target with a fraction of a cent shows whole cents" do
    @cat.update!(goal_type: "NEED", goal_cadence: 1, goal_cadence_frequency: 1, goal_target: 66_667)
    get users_budget_path(@budget.public_id)
    assert_select ".budget-grid__more", text: /\$66\.67 more needed this month/
    assert_select ".budget-grid__more .budget-grid__exact", count: 0
  end

  test "[reference] have a balance by a date: v1 funded is carried plus Assigned, left and percentage stay on the balance" do
    custom("balance", date: nil)
    seed_assigned_and_spent
    assert_equal [ 56_790, 153_210, 23, 0 ], api_category.values_at("goal_overall_funded", "goal_overall_left", "goal_percentage_complete", "goal_under_funded")
  end

  test "[engineering] a shown-only weekly target reports its snoozed state" do
    @cat.update!(goal_type: "NEED", goal_cadence: 2, goal_cadence_frequency: 1, goal_target: 200_000, goal_day: nil)
    @cat.month_category_for(DEC).update!(snoozed: true)
    get path(:target)
    assert_select "p", text: /Snoozed this month\./
  end

  test "[engineering] v1 omits progress after fully funding a yearly target or passing a repeat date" do
    yearly(date: "2026-12-20")
    MonthAssignment.set!(budget: @budget, category: @cat, month: DEC, amount: 200_000, user: @user)
    assert_equal 100, api_category.fetch("goal_percentage_complete")
    assert_unavailable_progress
    custom("fill_up", date: "2026-12-20", repeat: 2)
    assert_response :redirect
    assert_unavailable_progress
  end

  def assert_unavailable_progress
    travel_to(Date.new(2026, 12, 21)) do
      row = api_category
      assert_equal 0, row.fetch("goal_under_funded")
      %w[goal_percentage_complete goal_months_to_budget goal_overall_funded goal_overall_left].each do |key|
        assert_nil row.fetch(key), key
      end
    end
  end

  test "[inferred] a yearly target whose date has passed is treated like a repeating one: nothing needed, no figures" do
    yearly(date: "2027-02-05")
    travel_to(Date.new(2027, 2, 5)) { assert_equal 200_000, need(FEB) }
    [ Date.new(2027, 2, 6), Date.new(2027, 3, 3) ].each do |today|
      travel_to(today) do
        month = today.beginning_of_month
        assert_equal 0, need(month)
        get users_budget_path(@budget.public_id)
        assert_select ".budget-grid__need-text", text: "This target's saved due date has passed. The next repeat isn't calculated here."
        assert_select ".budget-grid__more", count: 0
        get path(:target)
        assert_select "p", text: "This target's saved due date has passed. The next repeat isn't calculated here."
        assert_select "p", text: /to go/, count: 0
        assert_equal 0, AutoAssign.build(@budget, "underfunded").needed
        assert_equal [ 0, nil, nil ], api_category.values_at("goal_under_funded", "goal_overall_funded", "goal_percentage_complete")
        assert_equal [ nil, nil ], api_category.values_at("goal_months_to_budget", "goal_overall_left")
      end
    end
  end

  test "TARGET-MODE-01 dated balance and Fill agree across grid, API and Underfunded" do
    seed_assigned_and_spent
    [ [ "balance", 48_210, 153_210, 23 ], [ "fill_up", 43_210, 143_210, 28 ] ].each do |mode, installment, left, percent|
      custom(mode, date: "2027-01-31", custom_has_date: "1")
      assert_redirected_to path(:target)
      assert_equal installment, need
      assert_equal [ installment, 56_790, left, percent ],
        api_category.values_at("goal_under_funded", "goal_overall_funded", "goal_overall_left", "goal_percentage_complete")
      get users_budget_path(@budget.public_id)
      assert_select ".budget-grid__need-text", text: "$#{format('%.2f', installment / 1000.0)} more needed this month"
      assert_equal installment, AutoAssign.underfunded_total(@budget, month: DEC)
      assert_equal [ [ @cat, installment ] ], AutoAssign.build(@budget, "underfunded").lines.map { |line| [ line.category, line.delta ] }
    end
  end

  test "dated balance uses prior retained money and current activity before cent rounding" do
    custom("balance", date: "2027-01-31", custom_has_date: "1")
    prior = @cat.month_category_for(DEC.prev_month)
    prior.update!(budgeted: 30_000, activity: -10_000)
    current = @cat.month_category_for(DEC)
    current.update!(budgeted: 56_790, activity: -10_000)
    assert_equal 38_210, need
    current.update!(activity: 10_000)
    assert_equal 28_210, need
    prior.update!(activity: -40_000)
    assert_equal 38_210, need
    current.update!(activity: -10_001)
    assert_equal 48_220, need
    assert_equal 153_220, need(JAN)
  end

  test "dated Balance stays monotone across zero available and Underfunded settles in one step" do
    custom("balance", date: "2027-01-31", custom_has_date: "1")
    MonthAssignment.set!(budget: @budget, category: @cat, month: DEC, amount: 56_790, user: @user)
    row = @cat.month_category_for(DEC)
    [ [ -56_780, 71_600 ], [ -56_790, 71_610 ], [ -56_800, 71_610 ] ].each do |activity, expected|
      row.update!(activity: activity)
      assert_equal expected, need
      assert_equal expected, AutoAssign.underfunded_total(@budget, month: DEC)
    end

    row.update!(activity: 0)
    writer = TransactionWriter.new(@budget)
    writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601,
      "amount" => -80_000, "payee_name" => "Store", "category_id" => @cat.public_id, "cleared" => "cleared"))
    assert_equal 83_210, need
    assert_equal 83_210, AutoAssign.build(@budget, "underfunded").needed
    url = users_budget_auto_assign_path(@budget.public_id)
    get url, params: { kind: "underfunded" }
    digest = css_select("input[name=digest]").first["value"]
    post url, params: { kind: "underfunded", digest: digest }
    assert_redirected_to users_budget_path(@budget.public_id)
    assert_equal [ 140_000, -80_000 ], row.reload.values_at("budgeted", "activity")
    assert_equal 0, need
    assert_empty AutoAssign.build(@budget, "underfunded").lines
    assert_no_difference "MoneyMovement.count" do
      post url, params: { kind: "underfunded", digest: digest }, headers: TURBO
    end
    undo
    assert_equal [ 56_790, -80_000 ], row.reload.values_at("budgeted", "activity")
    assert_equal 83_210, need
  end

  test "[engineering] a larger deficit wins over the dated Balance installment" do
    custom("balance", amount: "300", date: "2027-02-05", has_date: "1", custom_has_date: "1")
    MonthAssignment.set!(budget: @budget, category: @cat, month: DEC, amount: 50_000, user: @user)
    writer = TransactionWriter.new(@budget)
    writer.persist_new!(writer.build("account_id" => @account.public_id, "date" => Date.current.iso8601,
      "amount" => -300_000, "payee_name" => "Store", "category_id" => @cat.public_id, "cleared" => "cleared"))
    # Split the goal plus spending over three months and credit the $50 assigned.
    assert_equal 150_000, need
    get users_budget_path(@budget.public_id)
    assert_select ".budget-grid__need-text", text: "$150.00 more needed this month"
    underfunded = AutoAssign.build(@budget, "underfunded")
    # Underfunded takes the larger of the overspent amount and the need for an overspent category.
    assert_equal 250_000, underfunded.needed
  end

  test "[engineering] monthly and debt needs are whole cents, also for fractions of a cent from the API" do
    @cat.update!(goal_type: "NEED", goal_cadence: 1, goal_cadence_frequency: 1, goal_target: 66_667)
    assert_equal 66_670, need
    assert_equal 66_670, MonthlyTarget.remaining(@cat, DEC)
  end

  test "Undo of a step recorded before goal_created_on existed leaves no date on a category without a target" do
    yearly
    assert_not_nil @cat.reload.goal_created_on
    step = UndoStep.order(:id).last
    image = JSON.parse(step.before_json)
    image["target"]["cat"].each_value { |fields| fields.delete("goal_created_on") }
    step.update!(before_json: image.to_json)
    undo
    assert_nil @cat.reload.goal_type
    assert_nil @cat.goal_created_on
  end

  test "old target types: auto_need is unchanged against the former formulas" do
    # [engineering] the closed forms main used, for seeded old shapes.
    [ [ { goal_cadence: 1, goal_cadence_frequency: 1, goal_target_date: nil }, 100_000 ],
      [ { goal_cadence: 1, goal_cadence_frequency: 2, goal_target_date: Date.new(2027, 2, 28), goal_needs_whole_amount: false }, nil ],
      [ { goal_cadence: 0, goal_cadence_frequency: nil, goal_target_date: Date.new(2027, 2, 28), goal_needs_whole_amount: false }, 66_670 ] ].each do |attrs, expected|
      @cat.update!({ goal_type: "NEED", goal_target: 200_000, goal_day: nil, goal_needs_whole_amount: nil }.merge(attrs))
      MonthAssignment.set!(budget: @budget, category: @cat, month: DEC, amount: expected == 100_000 ? 100_000 : 0, user: @user)
      assert_equal expected, need if expected
    end
  end
end
