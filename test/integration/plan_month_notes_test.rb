require "test_helper"

class PlanMonthNotesTest < ActionDispatch::IntegrationTest
  TURBO = { "X-Turbo-Request-Id" => "t1" }.freeze

  setup do
    travel_to Date.new(2026, 12, 14)
    @user = User.create!(email_address: "month-note@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Plan notes")
    group = @budget.category_groups.create!(name: "Everyday")
    @category = group.categories.create!(budget: @budget, name: "Note dining")
    @category.month_categories.create!(month: Date.new(2026, 11, 1), budgeted: 40_000)
  end

  test "a two-line note only changes the chosen plan month and survives reopening" do
    knowledge = @budget.reload.server_knowledge
    before = [ MonthCategory.order(:id).pluck(:id, :budgeted, :activity), UndoStep.count ]
    patch "/users/budgets/#{@budget.public_id}/month-note/2026-11", params: { note: { body: "November line one\nNovember line two" } }, headers: TURBO
    assert_redirected_to users_budget_path(@budget.public_id, month: "2026-11")
    follow_redirect! headers: TURBO.dup
    assert_equal "November line one\nNovember line two", css_select("[data-month-note-text]").first.text
    # A note write moves the plan's knowledge for the months delta (#426) and nothing else here.
    assert_operator @budget.reload.server_knowledge, :>, knowledge
    assert_equal before, [ MonthCategory.order(:id).pluck(:id, :budgeted, :activity), UndoStep.count ]

    get users_budget_path(@budget.public_id), headers: TURBO
    assert_select "[data-month-note-text]", count: 0
    get users_budget_path(@budget.public_id, month: "2026-11")
    assert_equal "November line one\nNovember line two", css_select("[data-month-note-text]").first.text
    # #453: the API reads the stored note; another month has none.
    assert_equal "November line one\nNovember line two", MonthSerializer.new(@budget, Date.new(2026, 11, 1)).as_json[:note]
    assert_nil MonthSerializer.new(@budget, Date.new(2026, 12, 1)).as_json[:note]
  end

  test "a current note save leaves a real Undo step untouched" do
    patch target_update_users_budget_category_path(@budget.public_id, @category.public_id), params: { target: { amount: "20" } }, headers: TURBO
    steps = UndoStep.order(:id).map(&:attributes)
    assert_not_empty steps
    patch users_budget_month_note_path(@budget.public_id, "2026-12"), params: { note: { body: "Current only", budgeted: 1, month: "2026-11" } }
    assert_redirected_to users_budget_path(@budget.public_id)
    follow_redirect!
    assert_equal steps, UndoStep.order(:id).map(&:attributes)
    assert_equal "Current only", @budget.plan_month_notes.find_by!(month: Date.new(2026, 12, 1)).body
    assert_equal 40_000, @category.month_categories.find_by!(month: Date.new(2026, 11, 1)).budgeted
    assert_equal 1, @budget.plan_month_notes.count
  end

  test "other plans and unsupported months cannot be written" do
    other_user = User.create!(email_address: "other-month-note@example.com", password: "password123")
    other = PlanLifecycle.create_plan(other_user, name: "Other notes")
    [ [ other, "2026-12" ], [ @budget, "2027-01" ], [ @budget, "2026-10" ], [ @budget, "2026-99" ] ].each do |plan, month|
      patch "/users/budgets/#{plan.public_id}/month-note/#{month}", params: { note: { body: "no" } }, headers: TURBO
      assert_response :not_found
    end
  end
end
