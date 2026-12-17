require "test_helper"

# #409 Assign money in next month, #410 the Ready to Assign breakdown and the
# over-assigned warning. [reference] fixtures/undocumented/month_rollover/preview/
# next_month_preassignment.json, assignments/assign_amount/
# assign_more_than_ready_to_assign.json, views/month_navigation/
# picker_jump_to_mar_2027.json. [engineering] = our choices.
class NextMonthAssignTest < ActionDispatch::IntegrationTest
  TURBO = { "X-Turbo-Request-Id" => "t" }.freeze

  setup do
    # The labels name December and January, so the clock is fixed (travel_back runs by itself).
    travel_to Date.new(2026, 12, 15)
    @user = User.create!(email_address: "nextmonth@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Next plan")
    @december = Date.current.beginning_of_month
    @january = @december.next_month
    @token = @january.strftime("%Y-%m")
    @checking = Account.open!(budget: @budget, attributes: { "name" => "Checking", "type" => "checking", "balance" => 0 })
    @inflow = @budget.categories.not_deleted.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
    @groceries = @budget.categories.find_by!(name: "Groceries")
    @transportation = @budget.categories.find_by!(name: "Transportation")
    @writer = TransactionWriter.new(@budget)
    add(@inflow, 1_000_000)
    MonthAssignment.set!(budget: @budget, category: @groceries, month: @december, amount: 170_000, user: @user)
    add(@groceries, -210_000)
  end

  def add(category, amount)
    @writer.persist_new!(@writer.build("account_id" => @checking.public_id, "date" => Date.current.iso8601, "amount" => amount,
      "category_id" => category.public_id, "payee_name" => "P"))
  end

  def add_in(month, amount)
    @writer.persist_new!(@writer.build("account_id" => @checking.public_id, "date" => (month + 2).iso8601, "amount" => amount,
      "category_id" => @inflow.public_id, "payee_name" => "P"))
  end

  def rta(month) = ReadyToAssign.for(@budget, month).total

  def assigned(category, month) = MonthCategory.find_by(category_id: category.id, month: month)&.budgeted.to_i

  def assign(amount, month: @token, category: @transportation, headers: TURBO)
    params = { assigned: { amount: amount } }
    params[:month] = month unless month == :missing
    patch assign_users_budget_category_path(@budget.public_id, category.public_id), params: params, headers: headers
  end

  test "[reference] assigning 40.00 in January gives December 790.00 and January 750.00; removing it restores them" do
    assert_equal [ 830_000, 790_000 ], [ rta(@december), rta(@january) ]

    assign("40")
    assert_redirected_to users_budget_path(@budget.public_id, month: @token)
    assert_equal [ 790_000, 750_000 ], [ rta(@december), rta(@january) ]
    assert_equal 40_000, assigned(@transportation, @january)

    get users_budget_path(@budget.public_id)
    assert_select ".shell-pill-amount", text: "$790.00"
    get users_budget_path(@budget.public_id, month: @token)
    assert_select "dd.money", text: /\$750\.00/

    assign("0")
    assert_equal [ 830_000, 790_000 ], [ rta(@december), rta(@january) ]
    assign("40")
    assign("")
    # As in the grid, an empty field is refused ("Enter an amount") and writes nothing.
    assert_response :unprocessable_entity
    assert_equal [ 790_000, 750_000 ], [ rta(@december), rta(@january) ]
  end

  test "the next-month page has an editor per normal category, and past months stay read-only" do
    get users_budget_path(@budget.public_id, month: @token)
    assert_response :success
    assert_select "form.budget-grid__assigned[action*=?]", "/categories/#{@transportation.public_id}/assign?month=#{@token}"
    assert_select "[data-testid=assigned-editor-#{@groceries.public_id}]"
    assert_select "table", text: /read-only/, count: 0
    assert_select "p", text: /preview.*no rollover/m

    add_in(@december.prev_month, 1_000)
    get users_budget_path(@budget.public_id, month: @december.prev_month.strftime("%Y-%m"))
    assert_response :success
    assert_select "form.budget-grid__assigned", count: 0
  end

  test "assign takes the current month, the next month or nothing; a malformed month is a 404 and nothing is written" do
    assign("5", month: :missing)
    assert_redirected_to users_budget_path(@budget.public_id)
    assert_equal 5_000, assigned(@transportation, @december)

    assign("6", month: @december.strftime("%Y-%m"))
    assert_redirected_to users_budget_path(@budget.public_id)
    assert_equal 6_000, assigned(@transportation, @december)

    assign("7")
    assert_redirected_to users_budget_path(@budget.public_id, month: @token)
    assert_equal 7_000, assigned(@transportation, @january)

    [ "2026-13", "nope", "", "2027-1", "2027-01-01" ].each do |bad|
      assert_no_difference -> { MonthCategory.sum(:budgeted) } do
        assign("9", month: bad)
      end
      assert_response :not_found, "month=#{bad.inspect}"
    end
    assert_no_difference -> { MonthCategory.sum(:budgeted) } do
      patch assign_users_budget_category_path(@budget.public_id, @transportation.public_id), params: { assigned: { amount: "9" }, month: [ @token ] }, headers: TURBO
      assert_response :not_found
      patch assign_users_budget_category_path(@budget.public_id, @transportation.public_id), params: { assigned: { amount: "9" }, month: { a: @token } }, headers: TURBO
      assert_response :not_found
    end
  end

  test "[engineering] a well-formed month that is no longer allowed redirects to the plan with an alert and writes nothing" do
    [ @december.prev_month.strftime("%Y-%m"), @january.next_month.strftime("%Y-%m") ].each do |gone|
      assert_no_difference -> { MonthCategory.sum(:budgeted) } do
        assign("9", month: gone)
      end
      assert_redirected_to users_budget_path(@budget.public_id)
      follow_redirect!
      assert_select "p[role=alert]", text: "The month changed. Nothing was saved."
    end
  end

  test "a December plan page left open into January refuses its own form instead of writing to January" do
    get users_budget_path(@budget.public_id)
    assert_select "form.budget-grid__assigned[action*=?]", "/assign?month=#{@december.strftime('%Y-%m')}"

    travel_to Date.new(2027, 2, 3) do
      assert_no_difference -> { MonthCategory.sum(:budgeted) } do
        assign("9", month: @december.strftime("%Y-%m"))
      end
      assert_redirected_to users_budget_path(@budget.public_id)
    end
  end

  test "a category deleted in another tab redirects with its alert, on the next-month page and on the plan page" do
    gone = @budget.categories.find_by!(name: "Entertainment")
    original = MoneyMove.method(:assign!)
    refuse = lambda do |**|
      gone.update!(deleted: true)
      raise MoneyMove::Refused, "Enter an amount greater than zero."
    end
    [ [ @token, users_budget_path(@budget.public_id, month: @token) ], [ :missing, users_budget_path(@budget.public_id) ] ].each do |month, path|
      gone.update!(deleted: false)
      MoneyMove.define_singleton_method(:assign!, &refuse)
      begin
        assign("5", month: month, category: gone)
      ensure
        MoneyMove.define_singleton_method(:assign!, &original)
      end
      assert_redirected_to path
      follow_redirect!
      assert_select "p[role=alert]", text: /Nothing was changed/
    end
  end

  test "another user's plan cannot be assigned in" do
    other = User.create!(email_address: "other-next@example.com", password: "password123")
    foreign = PlanLifecycle.create_plan(other, name: "Foreign")
    category = foreign.categories.find_by!(name: "Groceries")
    assert_no_difference -> { MonthCategory.sum(:budgeted) } do
      patch assign_users_budget_category_path(foreign.public_id, category.public_id), params: { assigned: { amount: "9" }, month: @token }, headers: TURBO
    end
    assert_response :not_found
  end

  test "a refused amount re-renders the next-month page with the typed text kept" do
    assign("12abc")
    assert_response :unprocessable_entity
    assert_equal "true", response.headers["X-Budgetify-Assignment-Rejected"]
    assert_select "input#assigned_#{@transportation.public_id}[value=?]", "12abc"
    assert_select ".field__error", text: /Nothing was changed/
    assert_select "h2", text: /preview/
    assert_equal 0, assigned(@transportation, @january)
  end

  test "a reload of the next-month page clears Undo as on the plan page; the redirect back keeps it; a past month changes nothing" do
    undo_path = users_budget_undo_path(@budget.public_id)
    [ [ @token, users_budget_path(@budget.public_id, month: @token) ], [ :missing, users_budget_path(@budget.public_id) ] ].each do |month, path|
      assign("40", month: month)
      follow_redirect!
      assert_select "form[action=?] button:not([disabled])", undo_path, text: "Undo"

      steps = UndoStep.count
      add_in(@december.prev_month, 1_000)
      get users_budget_path(@budget.public_id, month: @december.prev_month.strftime("%Y-%m"))
      assert_response :success
      assert_equal steps, UndoStep.count, "a past month keeps the history"

      get path
      assert_select "form[action=?] button[disabled]", undo_path, text: "Undo"
    end
  end

  test "Undo and Redo work on the next-month page and return to it" do
    assign("40")
    follow_redirect!
    undo_path = users_budget_undo_path(@budget.public_id)
    assert_select "form[action=?] button:not([disabled])", undo_path, text: "Undo"

    post undo_path, headers: { "Referer" => "http://www.example.com#{users_budget_path(@budget.public_id, month: @token)}" }
    assert_redirected_to users_budget_path(@budget.public_id, month: @token)
    assert_equal [ 830_000, 790_000 ], [ rta(@december), rta(@january) ]
    post users_budget_redo_path(@budget.public_id), headers: { "Referer" => "http://www.example.com#{users_budget_path(@budget.public_id, month: @token)}" }
    assert_equal [ 790_000, 750_000 ], [ rta(@december), rta(@january) ]
  end

  test "Undo is refused when the amount changed since, and a January step stays valid once January is the current month" do
    assign("40")
    MonthAssignment.set!(budget: @budget, category: @transportation, month: @january, amount: 55_000, user: @user)
    post users_budget_undo_path(@budget.public_id)
    assert_equal UndoHistory::ASSIGN_STALE, flash[:undo_status]
    assert_equal 55_000, assigned(@transportation, @january)
    MonthAssignment.set!(budget: @budget, category: @transportation, month: @january, amount: 40_000, user: @user)

    travel_to(@january + 3) do
      post users_budget_undo_path(@budget.public_id)
      assert_not_equal UndoHistory::ASSIGN_STALE, flash[:undo_status]
      assert_equal 0, assigned(@transportation, @january)
      post users_budget_redo_path(@budget.public_id)
      assert_equal 40_000, assigned(@transportation, @january)
    end
  end

  test "a step for a month that is no longer the current or the next one is refused" do
    assign("40")
    travel_to(@january.next_month.next_month + 3) do
      post users_budget_undo_path(@budget.public_id)
      assert_equal UndoHistory::ASSIGN_STALE, flash[:undo_status]
    end
    assert_equal 40_000, assigned(@transportation, @january)
  end

  test "[reference] below 0.00 the header says so; at 0.00 and above it does not; no Fix This button [unverified]" do
    MonthAssignment.set!(budget: @budget, category: @transportation, month: @december, amount: 910_000, user: @user)
    get users_budget_path(@budget.public_id)
    assert_select ".shell-pill-amount", text: "-$80.00"
    assert_select ".shell-pill-warning", text: "You assigned more than you have"
    assert_select "button, a", text: /Fix This/, count: 0

    MonthAssignment.set!(budget: @budget, category: @transportation, month: @december, amount: 830_000, user: @user)
    get users_budget_path(@budget.public_id)
    assert_select ".shell-pill-warning", count: 0
    MonthAssignment.set!(budget: @budget, category: @transportation, month: @december, amount: 0, user: @user)
    get users_budget_path(@budget.public_id)
    assert_select ".shell-pill-warning", count: 0
  end

  test "the breakdown lists the lines with signed amounts and the total, in the header and on the month page" do
    assign("40")
    get users_budget_path(@budget.public_id)
    assert_select "button[data-testid=ready-breakdown-trigger][aria-haspopup=dialog]"
    assert_select "#ready-breakdown-panel[hidden][role=dialog]"
    assert_select "#ready-breakdown-panel dt", text: "Inflows to Ready to Assign"
    assert_select "#ready-breakdown-panel dd", text: "+$1,000.00"
    assert_select "#ready-breakdown-panel dt", text: "Assigned in future"
    assert_select "#ready-breakdown-panel dd", text: "-$40.00"
    assert_select ".ready-breakdown__line--total dd", text: "$790.00"

    get users_budget_path(@budget.public_id, month: @token)
    assert_select "#ready-breakdown-panel dt", text: "Ready to Assign left over from December"
    assert_select "#ready-breakdown-panel dd", text: "+$830.00"
    assert_select "#ready-breakdown-panel dt", text: "Cash overspending in December"
    assert_select ".ready-breakdown__line--total dd", text: "$750.00"
  end

  test "the Move money page and Auto-Assign use the same total" do
    MonthAssignment.set!(budget: @budget, category: @transportation, month: @december, amount: 5_000, user: @user)
    assign("40")
    get move_users_budget_category_path(@budget.public_id, @transportation.public_id)
    assert_response :success
    assert_select "option[value=ready_to_assign]", text: /785\.00/
    assert_equal 785_000, AutoAssign.build(@budget, "underfunded").ready
  end

  test "[engineering] Auto-Assign never funds a category with money assigned in a later month" do
    MonthAssignment.set!(budget: @budget, category: @transportation, month: @january, amount: 830_000, user: @user)
    assert_equal 0, rta(@december)
    plan = AutoAssign.build(@budget, "underfunded")
    assert_equal 0, plan.ready
    assert_equal 0, plan.lines.sum(&:delta)
  end

  test "the API's to_be_budgeted does not change with later assignments" do
    assign("40")
    token = @user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
    get "/v1/plans/#{@budget.public_id}/months/current", headers: { "Authorization" => "Bearer #{token}" }
    assert_equal 830_000, JSON.parse(response.body).dig("data", "month", "to_be_budgeted")
  end

  test "Ready to Assign costs a fixed number of queries, however many categories and months there are" do
    few = count_queries { ReadyToAssign.for(Budget.find(@budget.id), @december) }
    group = @budget.category_groups.create!(name: "Many")
    6.times { |i| group.categories.create!(budget: @budget, name: "Extra #{i}") }
    (1..4).each { |offset| MonthAssignment.set!(budget: @budget, category: @transportation, month: @december.next_month(offset), amount: 1_000 * offset, user: @user) }
    assert_equal few, count_queries { ReadyToAssign.for(Budget.find(@budget.id), @december) }
    assert_operator few, :<=, 12
    # Against the API's figure, the plan page gains the later-months sum, and loses the notes read.
    api = count_queries { MonthSerializer.new(Budget.find(@budget.id), @december).as_json }
    assert_operator few, :<=, api + 2
  end

  private
    def count_queries
      count = 0
      counter = ->(*, payload) { count += 1 unless payload[:name] == "SCHEMA" || payload[:cached] }
      ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { ActiveRecord::Base.uncached { yield } }
      count
    end
end
