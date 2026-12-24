require "test_helper"

# #59 VIEW-01 (slice 1): a saved view keeps its category predicate. Create a view
# from the plan page, navigate away and back, reload: the grid shows only the
# chosen categories. Presentation only. Fresh Start carries each view as an
# independent copy. Synthetic data.
# [reference T] VIEW-01: "Save a custom view and navigate away/back. It retains
# its category predicate. Fresh Start preserves an independent copy."
# [engineering] The name rules, plan scoping and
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

  test "a new view without category IDs is active and unfiltered in its own plan" do
    other = PlanLifecycle.create_plan(@user, name: "Other plan")
    get users_budget_path(@budget.public_id)
    all_rows = listed
    figures = css_select(".app-shell-inspector .shell-panel-row dd").map(&:text)
    assert_not_empty figures

    post users_budget_saved_views_path(@budget.public_id), params: { saved_view: { name: "Empty" } }
    view = @budget.saved_views.sole
    assert_empty view.category_ids
    assert_redirected_to users_budget_path(@budget.public_id, view: view.public_id)
    follow_redirect!
    assert_equal all_rows, listed
    assert_equal figures, css_select(".app-shell-inspector .shell-panel-row dd").map(&:text)
    assert_empty other.saved_views
    get users_budget_path(other.public_id, view: view.public_id)
    assert_response :not_found
  end

  test "bad input writes nothing: blank name, invalid categories, a duplicate name, another plan's category" do
    other = PlanLifecycle.create_plan(@user, name: "Other plan")
    foreign = other.category_groups.create!(name: "G").categories.create!(budget: other, name: "Foreign")

    save_view(name: "  ", categories: [ @groceries ])
    assert_redirected_to users_budget_path(@budget.public_id)
    follow_redirect!
    assert_select "[role=alert]", text: /Name can't be blank/

    deleted = @budget.categories.find_by!(deleted: true)
    [ [ "" ], [ "unknown" ], [ deleted.public_id ], [ foreign.public_id ] ].each do |ids|
      post users_budget_saved_views_path(@budget.public_id), params: { saved_view: { name: "Invalid", category_ids: ids } }
      follow_redirect!
      assert_select "[role=alert]", text: /Choose categories from this plan/
    end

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

  def group_cells(label) = css_select("tr.data-table__group td[data-label='#{label}']").map { |cell| cell.text.strip }
  def row_cells(name, label)
    row = css_select("tr.data-table__row").find { |tr| tr.css(".budget-grid__label").text.strip == name }
    row.css("td[data-label='#{label}']").text.strip
  end

  def add_activity(category, amount)
    account = @budget.accounts.first || Account.open!(budget: @budget, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    writer = TransactionWriter.new(@budget)
    writer.persist_new!(writer.build("account_id" => account.public_id, "date" => Date.current.iso8601, "amount" => amount,
      "payee_name" => "Shop", "category_id" => category.public_id, "cleared" => "uncleared"))
  end

  test "under an active view the group row is a subtotal of the shown rows and each row keeps its own amounts" do
    month = Date.current.beginning_of_month
    MonthAssignment.set!(budget: @budget, category: @rent, month: month, amount: 50_000, user: @user)
    add_activity(@groceries, -10_000)
    add_activity(@rent, -20_000)

    get users_budget_path(@budget.public_id)
    needs = css_select("tr.data-table__group").first
    assert_equal [ "$80.00", "-$30.00", "$50.00" ], %w[Assigned Activity Available].map { |l| needs.css("td[data-label='#{l}']").text.strip }

    save_view(name: "Food", categories: [ @groceries ])
    follow_redirect!
    assert_equal [ "Groceries" ], listed
    assert_equal [ "$30.00" ], group_cells("Assigned")
    assert_equal [ "-$10.00" ], group_cells("Activity")
    assert_equal [ "$20.00" ], group_cells("Available")
    assert_equal "30.00", css_select("input#assigned_#{@groceries.public_id}").first["value"]
    assert_equal "-$10.00", row_cells("Groceries", "Activity")
    assert_match(/\$20\.00\z/, row_cells("Groceries", "Available"))
    assert_select "tr.data-table__row .budget-grid__label", text: "Rent", count: 0
  end

  test "a name of 50 characters saves and 51 does not" do
    save_view(name: "a" * 50, categories: [ @groceries ])
    assert_equal 1, @budget.saved_views.count
    save_view(name: "b" * 51, categories: [ @groceries ])
    follow_redirect!
    assert_select "[role=alert]", text: /too long/
    assert_equal 1, @budget.saved_views.count
  end

  test "the database refuses two names that differ only by case, even past the model check" do
    @budget.saved_views.create!(name: "Food")
    twin = @budget.saved_views.new(name: "FOOD", public_id: SecureRandom.uuid)
    assert_raises(ActiveRecord::RecordNotUnique) { twin.save!(validate: false) }
    other = PlanLifecycle.create_plan(@user, name: "Other plan")
    assert other.saved_views.create!(name: "food").persisted?
  end

  test "an invalid assigned expression still renders the plan page with the views row" do
    save_view(name: "Food", categories: [ @groceries ])
    patch assign_users_budget_category_path(@budget.public_id, @groceries.public_id), params: { assigned: { amount: "10+" } }
    assert_response :unprocessable_entity
    assert_select "nav[aria-label='Saved views'] a", text: "Food"
    assert_select "span[role=alert]", text: /Nothing was changed/
    assert_equal 30_000, @groceries.reload.month_category_for(Date.current.beginning_of_month).budgeted
  end

  test "the hidden-categories link keeps the active view, both ways" do
    @dining.update!(hidden: true)
    save_view(name: "Food", categories: [ @groceries, @dining ])
    view = @budget.saved_views.sole
    get users_budget_path(@budget.public_id, view: view.public_id)
    assert_equal [ "Groceries" ], listed
    assert_select "a[href=?]", users_budget_path(@budget.public_id, hidden: 1, view: view.public_id), text: /Show 1 hidden category/

    get users_budget_path(@budget.public_id, view: view.public_id, hidden: 1)
    assert_equal %w[Dining Groceries], listed.map { |n| n.sub(" (hidden)", "") }.sort
    assert_select "a[href=?]", users_budget_path(@budget.public_id, view: view.public_id), text: "Hide hidden categories"
  end

  test "an active view says some categories are hidden by the current view (the wording YNAB shows), and View All clears it" do
    save_view(name: "Food <b>", categories: [ @groceries ])
    follow_redirect!
    assert_select "p[data-view-notice]", text: /\ASome categories are hidden by your current view\. View All\z/
    assert_select "p[data-view-notice] b", count: 0
    assert_select "p[data-view-notice] a[href=?]", users_budget_path(@budget.public_id), text: "View All"

    save_view(name: "Pair", categories: [ @groceries, @rent ])
    follow_redirect!
    assert_select "p[data-view-notice]", text: /\ASome categories are hidden by your current view\./

    save_view(name: "Everything", categories: [ @groceries, @rent, @dining ])
    follow_redirect!
    assert_select "p[data-view-notice]", count: 0
    get users_budget_path(@budget.public_id)
    assert_select "p[data-view-notice]", count: 0
  end

  test "the view notice keeps the hidden-categories toggle when View All is followed" do
    @dining.update!(hidden: true)
    save_view(name: "Food", categories: [ @groceries ])
    view = @budget.saved_views.sole
    get users_budget_path(@budget.public_id, view: view.public_id, hidden: 1)
    assert_select "p[data-view-notice]", text: /Some categories are hidden by your current view\./
    assert_select "p[data-view-notice] a[href=?]", users_budget_path(@budget.public_id, hidden: 1), text: "View All"
    get users_budget_path(@budget.public_id, view: view.public_id)
    assert_select "p[data-view-notice]", text: /Some categories are hidden by your current view\./
  end

  test "the saved notice shows once on the plan page" do
    save_view(name: "Food", categories: [ @groceries ])
    follow_redirect!
    assert_select "[role=status]", text: /View "Food" saved\./, count: 1
  end

  test "scoped totals match the audit vector: Needs with Groceries 0 assigned, -30 activity, -30 available" do
    @budget.money_movements.destroy_all
    MonthCategory.where(category: @groceries).update_all(budgeted: 0)
    add_activity(@groceries, -30_000)
    save_view(name: "Food", categories: [ @groceries ])
    follow_redirect!
    assert_equal [ "Groceries" ], listed
    assert_equal [ "$0.00" ], group_cells("Assigned")
    assert_equal [ "-$30.00" ], group_cells("Activity")
    assert_equal [ "-$30.00" ], group_cells("Available")
  end

  def manage_row(view) = css_select("[data-view-row='#{view.public_id}']")

  test "rename and change categories, together, keeps the view id and writes nothing else" do
    save_view(name: "Food", categories: [ @groceries ])
    view = @budget.saved_views.sole
    before = [ @budget.categories.order(:id).map(&:attributes), MonthCategory.order(:id).map(&:attributes) ]

    patch users_budget_saved_view_path(@budget.public_id, view.public_id),
      params: { saved_view: { name: "Home", category_ids: [ @rent.public_id, @dining.public_id ] } }
    assert_redirected_to users_budget_path(@budget.public_id, view: view.public_id)
    follow_redirect!
    assert_select "[role=status]", text: /View "Home" updated\./, count: 1
    assert_equal "Home", view.reload.name
    assert_equal %w[Dining Rent], view.categories.order(:name).pluck(:name)
    assert_equal %w[Rent Dining], listed
    assert_equal before, [ @budget.categories.order(:id).map(&:attributes), MonthCategory.order(:id).map(&:attributes) ]
  end

  test "a bad edit changes nothing: blank name, no categories, duplicate name, another plan's category" do
    other = PlanLifecycle.create_plan(@user, name: "Other plan")
    foreign = other.category_groups.create!(name: "G").categories.create!(budget: other, name: "Foreign")
    save_view(name: "Food", categories: [ @groceries ])
    save_view(name: "Rent", categories: [ @rent ])
    view = @budget.saved_views.find_by!(name: "Food")

    { [ "  ", [ @groceries ] ] => /can't be blank/, [ "Food", [] ] => /Choose at least one category/,
      [ "Food", [ @groceries, foreign ] ] => /Choose categories from this plan/, [ "rent", [ @groceries ] ] => /already used/ }.each do |(name, cats), message|
      patch users_budget_saved_view_path(@budget.public_id, view.public_id),
        params: { saved_view: { name: name, category_ids: cats.map(&:public_id) } }
      follow_redirect!
      assert_select "[role=alert]", text: message
      assert_equal [ "Food", [ "Groceries" ] ], [ view.reload.name, view.categories.pluck(:name) ]
    end
    # Saving a view with its own name (case changed) is not a clash with itself.
    patch users_budget_saved_view_path(@budget.public_id, view.public_id), params: { saved_view: { name: "FOOD", category_ids: [ @groceries.public_id ] } }
    assert_equal "FOOD", view.reload.name
  end

  # #228 follow-ups. [engineering] The repeated Edit, Save and Delete controls name the view,
  # a lost name race becomes the normal validation error, and a failed edit keeps the open view.
  test "the repeated Edit View, Save and Delete controls name their view" do
    save_view(name: "Food", categories: [ @groceries ])
    save_view(name: "Home", categories: [ @rent ])
    get users_budget_path(@budget.public_id)
    %w[Food Home].each do |name|
      row = "dialog#dlg-manage-views [data-view-row='#{@budget.saved_views.find_by!(name: name).public_id}']"
      assert_select "#{row} summary[aria-label=?]", "Edit view #{name}", text: "Edit View"
      assert_select "#{row} summary[aria-label=?]", "Delete view #{name}", text: "Delete"
      assert_select "#{row} button[aria-label=?]", "Save view #{name}", text: "Save"
      assert_select "#{row} button[aria-label=?]", "Confirm delete of view #{name}", text: "Delete"
    end
  end

  test "a name taken between the check and the write gives the normal validation error, not a 500, and writes nothing" do
    @budget.saved_views.create!(name: "Food")
    skip_name_check do
      view = SavedView.create_for(@budget, name: "food", category_public_ids: [ @groceries.public_id ])
      assert_not view.persisted?
      assert_includes view.errors.full_messages.to_sentence, "already used by another view"
      assert_equal 1, @budget.saved_views.count

      other = SavedView.create_for(@budget, name: "Home", category_public_ids: [ @rent.public_id ])
      other.update_for(name: "FOOD", category_public_ids: [ @rent.public_id ])
      assert_includes other.errors.full_messages.to_sentence, "already used by another view"
      assert_equal [ "Home", [ "Rent" ] ], [ other.reload.name, other.categories.pluck(:name) ]
    end
  end

  test "a failed create or edit goes back to the open view, not to the whole plan" do
    save_view(name: "Food", categories: [ @groceries ])
    save_view(name: "Home", categories: [ @rent ])
    food = @budget.saved_views.find_by!(name: "Food")
    home = @budget.saved_views.find_by!(name: "Home")

    patch users_budget_saved_view_path(@budget.public_id, home.public_id),
      params: { return_view: food.public_id, saved_view: { name: "food", category_ids: [ @rent.public_id ] } }
    assert_redirected_to users_budget_path(@budget.public_id, view: food.public_id)
    follow_redirect!
    assert_select "[role=alert]", text: /already used/
    assert_equal [ "Groceries" ], listed

    # The New View form's own hidden field, read from the page under the open view.
    get users_budget_path(@budget.public_id, view: food.public_id)
    field = css_select("dialog#dlg-new-view input[type=hidden][name=return_view]").sole
    post users_budget_saved_views_path(@budget.public_id),
      params: { field["name"] => field["value"], saved_view: { name: "", category_ids: [ @rent.public_id ] } }
    assert_redirected_to users_budget_path(@budget.public_id, view: food.public_id)

    # No open view, or a view id from another plan, goes back to the plan page as before.
    other = PlanLifecycle.create_plan(@user, name: "Other plan")
    foreign = other.saved_views.create!(name: "Away")
    patch users_budget_saved_view_path(@budget.public_id, home.public_id),
      params: { return_view: foreign.public_id, saved_view: { name: "food", category_ids: [ @rent.public_id ] } }
    assert_redirected_to users_budget_path(@budget.public_id)
    patch users_budget_saved_view_path(@budget.public_id, home.public_id), params: { saved_view: { name: "food", category_ids: [ @rent.public_id ] } }
    assert_redirected_to users_budget_path(@budget.public_id)
  end

  test "the New View and Edit forms under an open view carry that view so a failed edit comes back to it" do
    save_view(name: "Food", categories: [ @groceries ])
    food = @budget.saved_views.sole
    get users_budget_path(@budget.public_id, view: food.public_id)
    assert_select "dialog#dlg-manage-views input[type=hidden][name=return_view][value=?]", food.public_id
    assert_select "dialog#dlg-new-view input[type=hidden][name=return_view][value=?]", food.public_id
    get users_budget_path(@budget.public_id)
    assert_select "dialog#dlg-manage-views input[name=return_view]", count: 0
    assert_select "dialog#dlg-new-view input[name=return_view]", count: 0
  end

  def skip_name_check
    SavedView.send(:alias_method, :__name_unique_in_plan, :name_unique_in_plan)
    SavedView.send(:define_method, :name_unique_in_plan) { nil }
    yield
  ensure
    SavedView.send(:alias_method, :name_unique_in_plan, :__name_unique_in_plan)
    SavedView.send(:remove_method, :__name_unique_in_plan)
  end

  test "Manage Views lists each view with Edit View (prefilled), an inline Cancel and Delete, and Done" do
    save_view(name: "Food", categories: [ @groceries ])
    view = @budget.saved_views.sole
    get users_budget_path(@budget.public_id)
    assert_select "button", text: "Manage Views"
    assert_select "dialog#dlg-manage-views [data-view-row='#{view.public_id}'] summary", text: "Edit View"
    assert_select "dialog#dlg-manage-views input[name='saved_view[name]'][value=Food]"
    assert_select "dialog#dlg-manage-views input[type=checkbox][checked][value=?]", @groceries.public_id
    assert_select "dialog#dlg-manage-views input[type=checkbox][checked]", count: 1
    assert_select "dialog#dlg-manage-views details summary", text: "Delete"
    assert_select "dialog#dlg-manage-views details button", text: "Cancel"
    assert_select "dialog#dlg-manage-views details form[action=?] button", users_budget_saved_view_path(@budget.public_id, view.public_id), text: "Delete"
    assert_select "dialog#dlg-manage-views button", text: "Done"
  end

  test "Manage Views is always offered and lists the built-in views, without edit or delete, until there is a custom view" do
    get users_budget_path(@budget.public_id)
    assert_select "button", text: "Manage Views", count: 1
    assert_select "dialog#dlg-manage-views [data-built-in-view]", count: 4
    assert_select "dialog#dlg-manage-views [data-view-row]", count: 0
    assert_select "dialog#dlg-manage-views summary", count: 0
    assert_select "button", text: "Edit View", count: 0
  end

  test "an active custom view adds a toolbar Edit View button" do
    save_view(name: "Food", categories: [ @groceries ])
    food = @budget.saved_views.find_by!(name: "Food")
    get users_budget_path(@budget.public_id, view: food.public_id)
    assert_select "button[data-open-panel*=?]", food.public_id, text: "Edit View", count: 1
  end

  test "deleting a view removes the view and its links, restores the full grid, and never touches categories or amounts" do
    save_view(name: "Food", categories: [ @groceries ])
    save_view(name: "Pair", categories: [ @rent, @dining ])
    food = @budget.saved_views.find_by!(name: "Food")
    before = [ @budget.categories.order(:id).map(&:attributes), MonthCategory.order(:id).map(&:attributes), @budget.category_groups.order(:id).map(&:attributes) ]

    delete users_budget_saved_view_path(@budget.public_id, food.public_id)
    assert_redirected_to users_budget_path(@budget.public_id, manage_views: 1)
    follow_redirect!
    assert_select "section[data-dialog-open-on-load=dlg-manage-views]", count: 1
    assert_select "[role=status]", text: /View "Food" deleted\./, count: 1
    assert_equal %w[Dining Groceries Rent], listed.sort
    assert_equal [ "Pair" ], @budget.saved_views.pluck(:name)
    assert_equal 2, SavedViewCategory.count
    assert_equal before, [ @budget.categories.order(:id).map(&:attributes), MonthCategory.order(:id).map(&:attributes), @budget.category_groups.order(:id).map(&:attributes) ]

    get users_budget_path(@budget.public_id, view: food.public_id)
    assert_response :not_found
  end

  test "another plan's or user's view cannot be edited or deleted" do
    save_view(name: "Food", categories: [ @groceries ])
    view = @budget.saved_views.sole
    other = PlanLifecycle.create_plan(@user, name: "Other plan")
    patch users_budget_saved_view_path(other.public_id, view.public_id), params: { saved_view: { name: "X", category_ids: [ @groceries.public_id ] } }
    assert_response :not_found
    delete users_budget_saved_view_path(other.public_id, view.public_id)
    assert_response :not_found

    stranger = User.create!(email_address: "stranger-manage@example.com", password: "password123")
    sign_in_as(stranger)
    patch users_budget_saved_view_path(@budget.public_id, view.public_id), params: { saved_view: { name: "X", category_ids: [ @groceries.public_id ] } }
    assert_response :not_found
    delete users_budget_saved_view_path(@budget.public_id, view.public_id)
    assert_response :not_found
    assert_equal [ "Food" ], SavedView.pluck(:name)
  end

  test "a flash notice on a page without the grid (the Register) shows once" do
    account = @budget.accounts.first || Account.open!(budget: @budget, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    post users_budget_account_transactions_path(@budget.public_id, account.public_id),
      params: { transaction: { date: Date.current.iso8601, payee: "Shop", category_id: "", memo: "", outflow: "5", inflow: "" } }
    follow_redirect!
    assert_response :success
    assert_select "[role=status]", text: /Transaction saved\./, count: 1
  end

  test "[reference] under a view the Underfunded total covers only the view's categories; Ready to Assign and target totals do not change" do
    @groceries.update!(goal_type: "NEED", goal_cadence: 1, goal_target: 50_000)
    @rent.update!(goal_type: "NEED", goal_cadence: 1, goal_target: 70_000)
    save_view(name: "Food", categories: [ @groceries ])
    food = @budget.saved_views.find_by!(name: "Food")

    get users_budget_path(@budget.public_id)
    assert_select ".shell-panel-row", text: /Underfunded\s*\$90\.00/
    whole_ready = css_select(".shell-pill-amount").first.text.strip
    whole_targets = css_select(".shell-panel-row").find { |n| n.text.include?(Date.current.strftime("%B")) && n.text.include?("Targets") }&.text&.squish

    get users_budget_path(@budget.public_id, view: food.public_id)
    assert_select ".shell-panel-row", text: /Underfunded\s*\$20\.00/
    assert_equal whole_ready, css_select(".shell-pill-amount").first.text.strip
    assert_equal whole_targets, css_select(".shell-panel-row").find { |n| n.text.include?(Date.current.strftime("%B")) && n.text.include?("Targets") }&.text&.squish
  end

  test "[reference] under a view Assigned, Activity, Available and Left Over are summed over the view's categories only" do
    month = Date.current.beginning_of_month
    MonthAssignment.set!(budget: @budget, category: @groceries, month: month.prev_month, amount: 10_000, user: @user)
    account = @budget.accounts.create!(name: "Checking", type: "checking", balance: 0)
    @budget.transactions.create!(account: account, date: month, amount: -5_000, category: @groceries).apply_amounts!(1)
    save_view(name: "Rent only", categories: [ @rent ])
    rent_only = @budget.saved_views.find_by!(name: "Rent only")
    row = ->(label) { css_select(".shell-panel-row").find { |n| n.text.squish.start_with?(label) }.text.squish }

    get users_budget_path(@budget.public_id)
    whole = [ "Left Over from Last Month", "Assigned in", "Activity", "Available" ].map { |label| row.(label) }
    assert_equal [ "$10.00", "$30.00", "-$5.00", "$35.00" ], whole.map { |text| text[/-?\$[\d,.]+\z/] }

    get users_budget_path(@budget.public_id, view: rent_only.public_id)
    scoped = [ "Left Over from Last Month", "Assigned in", "Activity", "Available" ].map { |label| row.(label) }
    assert_equal [ "$0.00" ] * 4, scoped.map { |text| text[/-?\$[\d,.]+\z/] }
  end

  def manage_keys = css_select("dialog#dlg-manage-views [data-view-key]").map { |n| n["data-view-key"] }

  def move(key, direction) = patch(move_users_budget_saved_views_path(@budget.public_id), params: { key: key, direction: direction })

  test "[reference] Manage Views order: built-ins then custom views by default, one-place moves are saved and reopen Manage Views" do
    save_view(name: "Food", categories: [ @groceries ])
    food = @budget.saved_views.find_by!(name: "Food")
    get users_budget_path(@budget.public_id)
    assert_equal %w[underfunded overfunded money_available snoozed] + [ food.public_id ], manage_keys
    assert_select "dialog#dlg-manage-views [data-view-key=underfunded] button", text: "Move up", count: 0
    assert_select "dialog#dlg-manage-views [data-view-key=?] button", food.public_id, text: "Move down", count: 0

    move("snoozed", "up")
    assert_redirected_to users_budget_path(@budget.public_id, manage_views: 1)
    follow_redirect!
    assert_equal %w[underfunded overfunded snoozed money_available] + [ food.public_id ], manage_keys
    assert_equal %w[underfunded overfunded snoozed money_available], @budget.reload.view_order.first(4)

    move(food.public_id, "up")
    move(food.public_id, "up")
    move(food.public_id, "up")
    move(food.public_id, "up")
    get users_budget_path(@budget.public_id)
    assert_equal [ food.public_id, "underfunded", "overfunded", "snoozed", "money_available" ], manage_keys
    assert_equal %w[Underfunded Overfunded Snoozed Money\ Available], css_select("ul[aria-label=Filters] .shell-chip").map { |n| n.text.strip }.reject { |label| label == "All" || label.end_with?("Overspent") }
  end

  test "an unknown key or direction, and a move past either end, change nothing; another user's plan is not reachable" do
    before = @budget.reload.view_order
    move("nope", "up")
    move("snoozed", "sideways")
    move("underfunded", "up")
    move("snoozed", "down")
    assert_equal before, @budget.reload.view_order
    other = PlanLifecycle.create_plan(User.create!(email_address: "other-views@example.com", password: "password123"), name: "Other")
    patch move_users_budget_saved_views_path(other.public_id), params: { key: "snoozed", direction: "up" }
    assert_response :not_found
    assert_equal [], other.reload.view_order
  end

  test "deleting a view drops it from the saved order and a new view goes last" do
    save_view(name: "Food", categories: [ @groceries ])
    food = @budget.saved_views.find_by!(name: "Food")
    move(food.public_id, "up")
    delete users_budget_saved_view_path(@budget.public_id, food.public_id)
    get users_budget_path(@budget.public_id)
    assert_equal %w[underfunded overfunded money_available snoozed], manage_keys
    save_view(name: "Pair", categories: [ @rent, @dining ])
    get users_budget_path(@budget.public_id)
    assert_equal "Pair", @budget.saved_views.find_by!(public_id: manage_keys.last).name
  end
end
