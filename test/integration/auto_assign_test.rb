require "test_helper"

# Whole-plan Auto-Assign pages: preview (writes nothing), confirm (one Undo
# step) and the inspector rows. Synthetic data.
class AutoAssignIntegrationTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(email_address: "aa-int@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Auto plan")
    @month = Date.current.beginning_of_month
    @account = @budget.accounts.create!(name: "Checking", type: "checking", balance: 0)
    bills = @budget.category_groups.create!(name: "Bills")
    @rent = bills.categories.create!(budget: @budget, name: "Rent")
    @food = bills.categories.create!(budget: @budget, name: "Food")
    MonthlyTarget.set!(@rent, 50_000, month: @month)
    MonthlyTarget.set!(@food, 120_000, month: @month)
    @budget.transactions.create!(account: @account, date: @month, amount: -15_000, category: @rent).apply_amounts!(1)
    inflow = @budget.categories.find_by!(internal: true, name: "Inflow: Ready to Assign")
    @budget.transactions.create!(account: @account, date: @month, amount: 90_000 - rta, category: inflow).apply_amounts!(1)
  end

  def rta = MonthSerializer.new(@budget, @month).as_json.fetch(:to_be_budgeted)

  def assigned(category) = category.reload.month_category_for(@month).budgeted.to_i

  def path(kind) = users_budget_auto_assign_path(@budget.public_id, kind: kind)

  test "the plan page links the three rows and shows the Underfunded amount" do
    get users_budget_path(@budget.public_id)
    assert_select "a[href=?]", path("underfunded"), text: "Underfunded"
    assert_select "a[href=?]", path("reset_available"), text: "Reset Available Amounts"
    assert_select "a[href=?]", path("reset_assigned"), text: "Reset Assigned Amounts"
    assert_select ".shell-panel-row", text: /Underfunded\s*\$170\.00/
  end

  test "[reference] the Underfunded preview lists the lines, says one is partly funded, and writes nothing" do
    get path("underfunded")
    assert_response :success
    assert_select "h1", text: "Underfunded"
    assert_select "p", text: /1 category will be partially funded/
    assert_select "p", text: /1 category will be fully funded/
    assert_select "td", text: /Bills: Rent/
    assert_select "td", text: "+$50.00"
    assert_select "td", text: /Bills: Food \(partly funded\)/
    assert_select "td", text: "+$40.00"
    assert_select "button", text: "Assign Money"
    assert_select "a", text: "Cancel"
    assert_equal [ 0, 0 ], [ assigned(@rent), assigned(@food) ]
    assert_equal 90_000, rta
  end

  test "confirm writes the previewed lines as one step and Undo and Redo reverse and repeat it" do
    get path("underfunded")
    digest = css_select("input[name=digest]").first["value"]
    post users_budget_auto_assign_path(@budget.public_id), params: { kind: "underfunded", digest: digest }
    assert_redirected_to users_budget_path(@budget.public_id)
    assert_match(/Assigned \$90\.00 across 2 categories/, flash[:notice])
    assert_equal [ 50_000, 40_000 ], [ assigned(@rent), assigned(@food) ]
    assert_equal 0, rta
    assert_equal 1, UndoStep.where(budget: @budget).count

    post users_budget_undo_path(@budget.public_id)
    assert_equal [ 0, 0 ], [ assigned(@rent), assigned(@food) ]
    assert_equal 90_000, rta
    post users_budget_redo_path(@budget.public_id)
    assert_equal [ 50_000, 40_000 ], [ assigned(@rent), assigned(@food) ]
  end

  test "a stale digest is refused with nothing changed" do
    get path("underfunded")
    digest = css_select("input[name=digest]").first["value"]
    MonthAssignment.set!(budget: @budget, category: @food, month: @month, amount: 5_000, user: @user)
    post users_budget_auto_assign_path(@budget.public_id), params: { kind: "underfunded", digest: digest }
    assert_redirected_to users_budget_path(@budget.public_id)
    assert_match(/Nothing was changed/, flash[:alert])
    assert_equal [ 0, 5_000 ], [ assigned(@rent), assigned(@food) ]
  end

  test "Reset Available and Reset Assigned previews and confirms" do
    get path("reset_available")
    assert_select "p", text: /update the assigned amount for 1 category/
    assert_select "td", text: "+$15.00"
    assert_select "button", text: "Update Assigned Amounts"
    digest = css_select("input[name=digest]").first["value"]
    post users_budget_auto_assign_path(@budget.public_id), params: { kind: "reset_available", digest: digest }
    assert_equal 15_000, assigned(@rent)
    assert_equal 75_000, rta

    get path("reset_assigned")
    assert_select "td", text: "-$15.00"
    digest = css_select("input[name=digest]").first["value"]
    post users_budget_auto_assign_path(@budget.public_id), params: { kind: "reset_assigned", digest: digest }
    assert_equal 0, assigned(@rent)
    assert_equal 90_000, rta
  end

  test "an empty preview says so and has no confirm button" do
    get path("reset_assigned")
    assert_select "p", text: /No category would change/
    assert_select "button", text: /Update Assigned Amounts/, count: 0
  end

  test "an unknown kind goes back to the plan with a message" do
    get path("average_spent")
    assert_redirected_to users_budget_path(@budget.public_id)
    post users_budget_auto_assign_path(@budget.public_id), params: { kind: "average_spent", digest: "x" }
    assert_redirected_to users_budget_path(@budget.public_id)
    assert_equal [ 0, 0 ], [ assigned(@rent), assigned(@food) ]
  end

  test "another user's plan is a 404" do
    other = User.create!(email_address: "aa-other@example.com", password: "password123")
    budget = PlanLifecycle.create_plan(other, name: "Not yours")
    get users_budget_auto_assign_path(budget.public_id, kind: "underfunded")
    assert_response :not_found
    post users_budget_auto_assign_path(budget.public_id), params: { kind: "underfunded", digest: "x" }
    assert_response :not_found
  end

  test "[reference] a card owing 15 shows in the Underfunded amount, is listed last under Credit Card Payments once there is money, and is funded" do
    card = @budget.accounts.create!(name: "Visa", type: "creditCard", balance: 0)
    @budget.transactions.create!(account: card, date: @month, amount: -15_000, category: nil).apply_amounts!(1)
    inflow = @budget.categories.find_by!(internal: true, name: "Inflow: Ready to Assign")
    @budget.transactions.create!(account: @account, date: @month, amount: 400_000 - rta, category: inflow).apply_amounts!(1)

    get users_budget_path(@budget.public_id)
    assert_select ".shell-panel-row", text: /Underfunded\s*\$185\.00/

    get path("underfunded")
    assert_select "p", text: /3 categories will be fully funded/
    assert_select "td", text: /Credit Card Payments: Visa/
    assert_select "td", text: "+$15.00"
    digest = css_select("input[name=digest]").first["value"]

    post users_budget_auto_assign_path(@budget.public_id), params: { kind: "underfunded", digest: digest }
    assert_redirected_to users_budget_path(@budget.public_id)
    assert_equal 15_000, assigned(@budget.categories.find_by!(payment_account_id: card.id))
  end
end
