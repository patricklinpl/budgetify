require "test_helper"

# #59 VIEW-01 (slice 1): a saved view keeps its category predicate. Create a view
# from the plan page, navigate away and back, reload: the grid shows only the
# chosen categories. Presentation only. Fresh Start carries each view as an
# independent copy. Synthetic data.
# [reference T] VIEW-01: "Save a custom view and navigate away/back. It retains
# its category predicate. Fresh Start preserves an independent copy."
# [engineering] The name rules, the at-least-one-category rule, plan scoping and
# the views row above the grid are this app's own choices.
class SavedViewsTest < ActionDispatch::IntegrationTest
  setup do
    @user = User.create!(email_address: "views@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Views plan")
    @budget.categories.where(internal: false, payment_account_id: nil).update_all(deleted: true)
    @budget.category_groups.where(internal: false).where.not(name: Budget::CREDIT_CARD_PAYMENTS_GROUP_NAME).update_all(deleted: true)
    @needs = @budget.category_groups.create!(name: "Needs")
    @groceries = @needs.categories.create!(budget: @budget, name: "Groceries")
    @rent = @needs.categories.create!(budget: @budget, name: "Rent")
    wants = @budget.category_groups.create!(name: "Wants")
    @dining = wants.categories.create!(budget: @budget, name: "Dining")
    month = Date.current.beginning_of_month
    MonthAssignment.set!(budget: @budget, category: @groceries, month: month, amount: 30_000, user: @user)
  end

  def save_view(name:, categories:, budget: @budget)
    post users_budget_saved_views_path(budget.public_id),
      params: { saved_view: { name: name, category_ids: categories.map(&:public_id) } }
  end

  def listed = css_select("tr.data-table__row .budget-grid__label").map { |node| node.text.strip }

  test "saving a view lands on it, and it keeps its categories after navigating away and back and on reload" do
    save_view(name: "Food", categories: [ @groceries ])
    view = @budget.saved_views.sole
    assert_redirected_to users_budget_path(@budget.public_id, view: view.public_id)
    follow_redirect!
    assert_select "[role=status]", text: /View "Food" saved/
    assert_equal [ "Groceries" ], listed

    get users_budget_path(@budget.public_id)
    assert_includes listed, "Rent"
    assert_includes listed, "Dining"
    assert_select "nav[aria-label='Saved views'] a", text: "Food"

    get users_budget_path(@budget.public_id, view: view.public_id)
    assert_equal [ "Groceries" ], listed
    assert_select "a[aria-current=true]", text: "Food"
    get users_budget_path(@budget.public_id, view: view.public_id)
    assert_equal [ "Groceries" ], listed
  end

  test "a view with two categories in different groups keeps both groups and View All restores the grid" do
    save_view(name: "Mix", categories: [ @rent, @dining ])
    follow_redirect!
    assert_equal %w[Rent Dining], listed
    assert_select "tr.data-table__group", count: 2
    assert_select "nav[aria-label='Saved views'] a", text: "View All"
    get users_budget_path(@budget.public_id)
    assert_equal %w[Dining Groceries Rent], listed.sort
  end

  test "a view is presentation only: no category, assignment or amount changes" do
    before = [ @budget.categories.order(:id).map(&:attributes), MonthCategory.order(:id).map(&:attributes) ]
    save_view(name: "Food", categories: [ @groceries ])
    follow_redirect!
    after = [ @budget.categories.order(:id).map(&:attributes), MonthCategory.order(:id).map(&:attributes) ]
    assert_equal before, after
  end

  test "bad input writes nothing: blank name, no categories, a duplicate name, another plan's category" do
    other = PlanLifecycle.create_plan(@user, name: "Other plan")
    foreign = other.category_groups.create!(name: "G").categories.create!(budget: other, name: "Foreign")

    save_view(name: "  ", categories: [ @groceries ])
    assert_redirected_to users_budget_path(@budget.public_id)
    follow_redirect!
    assert_select "[role=alert]", text: /Name can't be blank/

    save_view(name: "Empty", categories: [])
    follow_redirect!
    assert_select "[role=alert]", text: /Choose at least one category/

    save_view(name: "Mixed", categories: [ @groceries, foreign ])
    follow_redirect!
    assert_select "[role=alert]", text: /Choose categories from this plan/

    save_view(name: "Food", categories: [ @groceries ])
    save_view(name: "food", categories: [ @rent ])
    follow_redirect!
    assert_select "[role=alert]", text: /already used/
    assert_equal [ "Food" ], @budget.saved_views.pluck(:name)
    assert_equal 1, SavedViewCategory.count
  end

  test "a view of one plan is not visible, openable or writable from another plan or user" do
    save_view(name: "Food", categories: [ @groceries ])
    view = @budget.saved_views.sole
    other = PlanLifecycle.create_plan(@user, name: "Other plan")

    get users_budget_path(other.public_id)
    assert_select "nav[aria-label='Saved views']", count: 0
    get users_budget_path(other.public_id, view: view.public_id)
    assert_response :not_found

    save_view(name: "Cross", categories: [ @groceries ], budget: other)
    assert_equal 0, other.saved_views.count

    stranger = User.create!(email_address: "stranger-views@example.com", password: "password123")
    sign_in_as(stranger)
    get users_budget_path(@budget.public_id, view: view.public_id)
    assert_response :not_found
    post users_budget_saved_views_path(@budget.public_id), params: { saved_view: { name: "X", category_ids: [ @groceries.public_id ] } }
    assert_response :not_found
    assert_equal 1, SavedView.count
  end

  test "Fresh Start carries a view as an independent copy that uses the new plan's categories" do
    save_view(name: "Food", categories: [ @groceries, @rent ])
    original_view = @budget.saved_views.sole

    fresh = PlanLifecycle.fresh_start(@budget)
    copy = fresh.saved_views.sole
    assert_equal "Food", copy.name
    assert_not_equal original_view.public_id, copy.public_id
    assert_equal %w[Groceries Rent], copy.categories.order(:name).pluck(:name)
    assert_empty copy.categories.pluck(:id) & @budget.categories.pluck(:id)
    assert_equal [ @groceries.id, @rent.id ].sort, original_view.reload.categories.pluck(:id).sort

    # Independent: changing one side never reaches the other.
    original_view.update!(name: "Renamed")
    original_view.saved_view_categories.where(category: @rent).destroy_all
    assert_equal "Food", copy.reload.name
    assert_equal 2, copy.categories.count

    get users_budget_path(fresh.public_id, view: copy.public_id)
    assert_response :success
    assert_equal %w[Groceries Rent], listed.sort
  end

  test "Fresh Start leaves out categories that did not carry, and does not copy a view left empty" do
    save_view(name: "Food", categories: [ @groceries, @dining ])
    save_view(name: "Gone", categories: [ @dining ])
    @dining.update!(deleted: true)

    fresh = PlanLifecycle.fresh_start(@budget)
    assert_equal [ "Food" ], fresh.saved_views.pluck(:name)
    assert_equal [ "Groceries" ], fresh.saved_views.sole.categories.pluck(:name)
    assert_equal 2, @budget.saved_views.count
  end
end
