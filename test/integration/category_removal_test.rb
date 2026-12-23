require "test_helper"

# Deleting a group or a category (#411). The numbers come from
# fixtures/undocumented/categories/delete_group/*.json and delete_category/*.json
# [reference]: assigned only 12.00 (Ready to Assign 978.00 -> 990.00); history
# 10.00 / -5.00 / 5.00 with Ready to Assign unchanged at 990.00.
class CategoryRemovalTest < ActionDispatch::IntegrationTest
  # Sign-in is rate limited per address; every test signs in once.
  setup do
    Rails.cache.clear
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    follow_redirect!
    @plan = PlanLifecycle.create_plan(@user, name: "Removal checks")
    @account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 990_000 })
    @month = Date.current.beginning_of_month
    @group = @plan.category_groups.create!(name: "AUD Temp")
    @dest_group = @plan.category_groups.create!(name: "AUD Keep")
    @dest = @dest_group.categories.create!(budget: @plan, name: "AUD Dest")
  end

  teardown { Rails.cache.clear }

  test "[reference] an empty group and a category with no history are removed at once" do
    category = @plan.category_groups.create!(name: "Lonely").categories.create!(budget: @plan, name: "Nothing")
    empty = @plan.category_groups.create!(name: "Empty")
    get edit_users_budget_category_path(@plan.public_id, category.public_id)
    assert_select "#removal dialog", count: 0
    assert_select "#removal form[action=?]", users_budget_category_path(@plan.public_id, category.public_id), count: 1
    before = [ rta, @account.reload.balance ]
    delete_category(category, digest: digest_of_page)
    assert_redirected_to users_budget_path(@plan.public_id)
    assert category.reload.deleted?
    get edit_users_budget_category_group_path(@plan.public_id, empty.public_id)
    assert_select "#removal dialog", count: 0
    delete_group(empty, digest: digest_of_page)
    assert empty.reload.deleted?
    assert_equal before, [ rta, @account.reload.balance ]
    assert_equal 0, @plan.money_movements.count
  end

  test "[reference] assigned only: confirm, cancel changes nothing, confirm returns 12.00 (978.00 to 990.00)" do
    category = @group.categories.create!(budget: @plan, name: "AUD Cat D")
    MonthAssignment.set!(budget: @plan, category: category, month: @month, amount: 12_000, user: @user)
    assert_equal 978_000, rta
    before = snapshot(category)
    get edit_users_budget_category_group_path(@plan.public_id, @group.public_id)
    assert_select "#dlg-delete-group", text: /There is money currently assigned to AUD Temp\. When you delete this category group, all assigned amounts will be moved to Ready to Assign\./
    assert_select "#dlg-delete-group", text: /\$12\.00/
    assert_select "#dlg-delete-group select", count: 0
    assert_equal before, snapshot(category), "opening and cancelling the dialog writes nothing"

    delete_group(@group, digest: digest_of_page, return_assigned: nil)
    assert_response :unprocessable_entity
    assert_equal before, snapshot(category)

    digest = digest_of_page
    assert_difference -> { @plan.money_movements.count }, 1 do
      delete_group(@group, digest: digest, return_assigned: "1")
    end
    assert_redirected_to users_budget_path(@plan.public_id)
    assert_equal 990_000, rta
    assert @group.reload.deleted?
    assert category.reload.deleted?
    assert_not MonthCategory.exists?(category_id: category.id)
    reverse = @plan.money_movements.order(:id).last
    assert_equal [ category.id, nil, 12_000, @month, @user.id ], [ reverse.from_category_id, reverse.to_category_id, reverse.amount, reverse.month, reverse.performed_by_user_id ]
    assert_equal 990_000, @account.reload.balance
  end

  test "[engineering] two months that cancel out still need the confirmation, with one reverse movement per month" do
    category = @group.categories.create!(budget: @plan, name: "Cancelling")
    MonthCategory.create!(category: category, month: @month, budgeted: 4_000)
    MonthCategory.create!(category: category, month: @month.next_month, budgeted: -4_000)
    assert_equal 0, CategoryRemoval.impact([ category ])[:assigned]
    assert_equal :confirm, CategoryRemoval.state(CategoryRemoval.impact([ category ]))
    get edit_users_budget_category_path(@plan.public_id, category.public_id)
    assert_select "#dlg-delete-category input[name=return_assigned]", count: 1
    delete_category(category, digest: digest_of_page)
    assert_response :unprocessable_entity
    assert_not category.reload.deleted?
    assert_difference -> { @plan.money_movements.count }, 2 do
      delete_category(category, digest: digest_of_page, return_assigned: "1")
    end
    assert category.reload.deleted?
    assert_equal [ [ @month, 4_000, category.id, nil ], [ @month.next_month, 4_000, nil, category.id ] ],
      @plan.money_movements.order(:month).pluck(:month, :amount, :from_category_id, :to_category_id)
  end

  test "[reference] history: choose a replacement; 10.00 / -5.00 / 5.00 move, Ready to Assign stays; cancel changes nothing" do
    category = @group.categories.create!(budget: @plan, name: "AUD Group R")
    MonthAssignment.set!(budget: @plan, category: category, month: @month, amount: 10_000, user: @user)
    spend(category, -5_000)
    rta_before = rta
    balance_before = @account.reload.balance
    before = snapshot(category)

    get edit_users_budget_category_group_path(@plan.public_id, @group.public_id)
    assert_select "#dlg-delete-group", text: /All 1 category in the group AUD Temp will be reassigned to the selected category/
    assert_select "#dlg-delete-group", text: /1 transaction line/
    assert_select "#dlg-delete-group select#removal_replacement_id[required] option", text: "AUD Keep: AUD Dest"
    assert_equal before, snapshot(category)

    # No choice: refused with a reason, nothing written.
    delete_group(@group, digest: digest_of_page)
    assert_response :unprocessable_entity
    assert_select ".plan-settings__errors", text: /Choose a replacement category/
    assert_select "#dlg-delete-group[open], #dlg-delete-group", count: 1
    assert_select "#dlg-delete-group .dialog__body .field__error[role=alert]", text: /Choose a replacement category/
    assert_select "#dlg-delete-group button[type=submit][disabled]", count: 1
    assert_equal before, snapshot(category)

    delete_group(@group, digest: digest_of_page, replacement_id: @dest.public_id)
    assert_redirected_to users_budget_path(@plan.public_id)
    row = MonthCategory.find_by!(category_id: @dest.id, month: @month)
    assert_equal [ 10_000, -5_000, 5_000 ], [ row.budgeted, row.activity, row.budgeted + row.activity ]
    assert_equal rta_before, rta
    assert_equal balance_before, @account.reload.balance
    assert_equal @dest.id, Transaction.where(category_id: @dest.id).sole.category_id
    assert @group.reload.deleted?
    assert category.reload.deleted?
    assert_equal 0, MonthCategory.where(category_id: category.id).count
    # [reference] with_history.json: one movement from the deleted category to the replacement, 10.00.
    move = @plan.money_movements.order(:id).last
    assert_equal [ category.id, @dest.id, 10_000, @month ], [ move.from_category_id, move.to_category_id, move.amount, move.month ]
  end

  test "[inferred] one movement per category and month with an assigned amount, a negative one the other way, none for zero" do
    category = @group.categories.create!(budget: @plan, name: "Several")
    MonthCategory.create!(category: category, month: @month.prev_month, budgeted: 4_000)
    MonthCategory.create!(category: category, month: @month, budgeted: -1_500)
    MonthCategory.create!(category: category, month: @month.next_month, budgeted: 0, activity: 0)
    spend(category, -100)
    assert_difference -> { @plan.money_movements.count }, 2 do
      delete_category(category, digest: digest_for_category(category), replacement_id: @dest.public_id)
    end
    moves = @plan.money_movements.order(:id).last(2).map { |m| [ m.month, m.from_category_id, m.to_category_id, m.amount ] }
    assert_equal [ [ @month.prev_month, category.id, @dest.id, 4_000 ], [ @month, @dest.id, category.id, 1_500 ] ], moves
  end

  test "[engineering] the dialog shows this month's available, names the month, and ignores later months" do
    category = @group.categories.create!(budget: @plan, name: "AUD Future")
    MonthAssignment.set!(budget: @plan, category: category, month: @month, amount: 3_000, user: @user)
    MonthAssignment.set!(budget: @plan, category: category, month: @month.next_month, amount: 25_000, user: @user)
    spend(category, -1_000)
    get edit_users_budget_category_path(@plan.public_id, category.public_id)
    assert_select "#dlg-delete-category", text: /\$2\.00\s+available in #{@month.strftime('%B %Y')}/
    assert_select "#dlg-delete-category", text: /\$28\.00\s+assigned in all months/
    delete_category(category, digest: digest_of_page)
    assert_equal 2_000, response.parsed_body.then { CategoryRemoval.impact([ category ])[:available] }
  end

  test "[engineering] an overspent month last month restarts at zero in the dialog" do
    category = @group.categories.create!(budget: @plan, name: "Overspent")
    spend(category, -20_000, date: @month.prev_month)
    MonthAssignment.set!(budget: @plan, category: category, month: @month, amount: 6_000, user: @user)
    spend(category, -1_000)
    get edit_users_budget_category_path(@plan.public_id, category.public_id)
    assert_select "#dlg-delete-category", text: /\$5\.00\s+available in/
    assert_equal 5_000, CategoryRemoval.impact([ category ])[:available]
  end

  test "[engineering] every state says how many categories go and how many are hidden" do
    empty = @plan.category_groups.create!(name: "Empty")
    get edit_users_budget_category_group_path(@plan.public_id, empty.public_id)
    assert_select "#removal p", text: "This group has no categories. It is deleted at once."

    plain = @plan.category_groups.create!(name: "Two")
    plain.categories.create!(budget: @plan, name: "Shown")
    plain.categories.create!(budget: @plan, name: "Tucked", hidden: true, goal_type: "NEED", goal_target: 1_000)
    get edit_users_budget_category_group_path(@plan.public_id, plain.public_id)
    assert_select "#removal", text: /This group has no transactions or assigned money/
    assert_select "#removal", text: /Deleting it deletes 2 categories, 1 of them hidden/
    assert_select "#removal", text: /has no categories/, count: 0

    MonthAssignment.set!(budget: @plan, category: plain.categories.first, month: @month, amount: 1_000, user: @user)
    get edit_users_budget_category_group_path(@plan.public_id, plain.public_id)
    assert_select "#dlg-delete-group", text: /2 categories will be deleted, 1 of them hidden/

    spend(plain.categories.first, -100)
    get edit_users_budget_category_group_path(@plan.public_id, plain.public_id)
    assert_select "#dlg-delete-group", text: /2 categories will be deleted, 1 of them hidden/
  end

  test "MonthAssignment.set! writes nothing for a deleted category and returns the error" do
    category = @group.categories.create!(budget: @plan, name: "Gone soon")
    stale = Category.find(category.id)
    category.update!(deleted: true)
    saved = assert_no_difference([ -> { MonthCategory.count }, -> { MoneyMovement.count } ]) do
      MonthAssignment.set!(budget: @plan, category: stale, month: @month, amount: 5_000, user: @user)
    end
    assert_equal [ "The category was deleted" ], saved.errors.full_messages
  end

  test "[engineering] a replacement already paired with another loan keeps it; the deleted category's pairing ends" do
    kept = @group.categories.create!(budget: @plan, name: "Kept loan")
    gone = @group.categories.create!(budget: @plan, name: "Gone loan")
    loan_a = Account.open!(budget: @plan, attributes: { "name" => "Loan A", "type" => "autoLoan", "balance" => 0, "paired_category_id" => kept.id })
    loan_b = Account.open!(budget: @plan, attributes: { "name" => "Loan B", "type" => "autoLoan", "balance" => 0, "paired_category_id" => gone.id })
    spend(gone, -100)
    delete_category(gone, digest: digest_for_category(gone), replacement_id: kept.public_id)
    assert_equal kept.id, loan_a.reload.paired_category_id
    assert_nil loan_b.reload.paired_category_id
  end

  test "[engineering] a group with two loan-paired categories ends both pairings, and a deleted loan does not count" do
    loans = %w[A B].map do |name|
      category = @group.categories.create!(budget: @plan, name: "Pay #{name}")
      Account.open!(budget: @plan, attributes: { "name" => "Loan #{name}", "type" => "autoLoan", "balance" => 0, "paired_category_id" => category.id })
    end
    history = @group.categories.first
    MonthAssignment.set!(budget: @plan, category: history, month: @month, amount: 1_000, user: @user)
    CategoryRemoval.delete_group!(@group, replacement: @dest, user: @user)
    assert_equal [ nil, nil ], loans.map { |loan| loan.reload.paired_category_id }

    gone = @dest_group.categories.create!(budget: @plan, name: "Gone")
    live, old = loans
    live.update!(paired_category_id: gone.id)
    old.update_columns(deleted: true, paired_category_id: @dest.id)
    CategoryRemoval.delete_category!(gone, replacement: @dest, user: @user)
    assert_equal @dest.id, live.reload.paired_category_id
  end

  test "[engineering] an assignment to a category deleted meanwhile writes nothing and says so on the plan" do
    category = @group.categories.create!(budget: @plan, name: "Raced")
    original = MoneyMove.method(:assign!)
    MoneyMove.define_singleton_method(:assign!) do |**options|
      Category.where(id: category.id).update_all(deleted: true)
      original.call(**options)
    end
    patch assign_users_budget_category_path(@plan.public_id, category.public_id), params: { assigned: { amount: "5" } }
    assert_redirected_to users_budget_path(@plan.public_id)
    follow_redirect!
    assert_select "[role=alert]", text: "The category was deleted. Nothing was changed."
    assert_not MonthCategory.exists?(category_id: category.id)
  ensure
    MoneyMove.define_singleton_method(:assign!, original) if original
  end

  test "[engineering] a pairing moves to a replacement that is not paired" do
    gone = @group.categories.create!(budget: @plan, name: "Gone loan")
    loan = Account.open!(budget: @plan, attributes: { "name" => "Loan", "type" => "autoLoan", "balance" => 0, "paired_category_id" => gone.id })
    spend(gone, -100)
    delete_category(gone, digest: digest_for_category(gone), replacement_id: @dest.public_id)
    assert_equal @dest.id, loan.reload.paired_category_id
  end

  test "[engineering] the notice names a saved view removed because it became empty" do
    category = @group.categories.create!(budget: @plan, name: "Only member")
    @plan.saved_views.create!(name: "Doomed view").saved_view_categories.create!(category: category)
    delete_category(category, digest: digest_for_category(category))
    assert_redirected_to users_budget_path(@plan.public_id)
    assert_equal "Category deleted. Saved view \"Doomed view\" was removed because it became empty.", flash[:notice]
  end

  test "a schedule line added after the page was shown refuses the deletion with nothing written" do
    category = @group.categories.create!(budget: @plan, name: "Scheduled")
    MonthAssignment.set!(budget: @plan, category: category, month: @month, amount: 1_000, user: @user)
    get edit_users_budget_category_path(@plan.public_id, category.public_id)
    digest = digest_of_page
    parent = @plan.scheduled_transactions.create!(account: @account, date_first: Date.current.tomorrow, date_next: Date.current.tomorrow, frequency: "monthly", amount: -500)
    parent.scheduled_sub_transactions.create!(category: category, amount: -500)
    before = snapshot(category)
    delete_category(category, digest: digest, return_assigned: "1")
    assert_response :unprocessable_entity
    assert_select ".plan-settings__errors", text: /This changed while you were looking at it/
    assert_not category.reload.deleted?
    assert_equal before, snapshot(category)
  end

  test "a deleted schedule line is not history and stays untouched" do
    category = @group.categories.create!(budget: @plan, name: "Scheduled")
    parent = @plan.scheduled_transactions.create!(account: @account, date_first: Date.current.tomorrow, date_next: Date.current.tomorrow, frequency: "monthly", amount: -500)
    line = parent.scheduled_sub_transactions.create!(category: category, amount: -500)
    line.update!(deleted: true)
    assert_equal 0, CategoryRemoval.impact([ category ])[:scheduled_transactions]
    assert_equal :now, CategoryRemoval.state(CategoryRemoval.impact([ category ]))
    delete_category(category, digest: digest_for_category(category))
    assert category.reload.deleted?
  end

  test "moving a split schedule's line stamps its schedule so a delta request returns it" do
    category = @group.categories.create!(budget: @plan, name: "Scheduled")
    parent = @plan.scheduled_transactions.create!(account: @account, date_first: Date.current.tomorrow, date_next: Date.current.tomorrow, frequency: "monthly", amount: -500)
    parent.scheduled_sub_transactions.create!(category: category, amount: -500)
    stamp = parent.reload.knowledge
    delete_category(category, digest: digest_for_category(category), replacement_id: @dest.public_id)
    assert_operator parent.reload.knowledge, :>, stamp
  end

  test "a source month that was set then cleared keeps the replacement month unchanged" do
    source = @group.categories.create!(budget: @plan, name: "Cleared")
    MonthAssignment.set!(budget: @plan, category: @dest, month: @month, amount: 5_000, user: @user)
    row = MonthCategory.find_by!(category: @dest, month: @month)
    original_updated_at = 2.days.ago.change(usec: 0)
    row.update_columns(updated_at: original_updated_at, created_at: original_updated_at)
    MonthAssignment.set!(budget: @plan, category: source, month: @month, amount: 1_000, user: @user)
    MonthAssignment.set!(budget: @plan, category: source, month: @month, amount: 0, user: @user)

    delete_category(source, digest: digest_for_category(source), replacement_id: @dest.public_id)
    assert_redirected_to users_budget_path(@plan.public_id)
    assert source.reload.deleted?
    row.reload
    assert_equal 5_000, row.budgeted
    assert_equal original_updated_at, row.updated_at
  end

  test "CategoryRemoval.delete_category! keeps replacement month when deleted row was set then cleared" do
    source = @group.categories.create!(budget: @plan, name: "Cleared direct")
    MonthAssignment.set!(budget: @plan, category: @dest, month: @month, amount: 5_000, user: @user)
    row = MonthCategory.find_by!(category: @dest, month: @month)
    original_updated_at = 2.days.ago.change(usec: 0)
    row.update_columns(updated_at: original_updated_at, created_at: original_updated_at)
    MonthAssignment.set!(budget: @plan, category: source, month: @month, amount: 1_000, user: @user)
    MonthAssignment.set!(budget: @plan, category: source, month: @month, amount: 0, user: @user)

    result = CategoryRemoval.delete_category!(source, replacement: @dest, user: @user)
    assert_equal @dest.public_id, result[:migrated_to]
    assert source.reload.deleted?
    row.reload
    assert_equal 5_000, row.budgeted
    assert_equal original_updated_at, row.updated_at
  end

  test "a group of four with a hidden category, history, targets, other months and a move between it and the replacement" do
    cats = %w[One Two Three Four].map { |n| @group.categories.create!(budget: @plan, name: n) }
    cats[3].update!(hidden: true)
    cats[0].update!(goal_type: "NEED", goal_target: 50_000)
    @dest.update!(goal_type: "NEED", goal_target: 7_000)
    last = @month.prev_month
    cats.each_with_index { |c, i| MonthCategory.create!(category: c, month: last, budgeted: 1_000 * (i + 1)) }
    cats.each_with_index { |c, i| MonthCategory.create!(category: c, month: @month.next_month, budgeted: 500 * (i + 1)) }
    MonthCategory.create!(category: @dest, month: last, budgeted: 250, snoozed: true)
    cats.each_with_index { |c, i| MonthAssignment.set!(budget: @plan, category: c, month: @month, amount: 2_000 * (i + 1), user: @user) }
    MonthAssignment.set!(budget: @plan, category: @dest, month: @month, amount: 3_000, user: @user)
    spend(cats[0], -1_100)
    spend(cats[3], -900)
    spend(cats[3], -400, date: last.beginning_of_month + 3)
    split = @plan.transactions.create!(account: @account, payee: @plan.payees.create!(name: "Split shop"), category: nil, date: Date.current, amount: -3_000, cleared: "cleared", approved: true)
    split.sub_transactions.create!(category: cats[1], amount: -1_000)
    split.sub_transactions.create!(category: cats[2], amount: -2_000)
    TransactionWriter.new(@plan).apply_all_amounts!(split, +1)
    sched = @plan.scheduled_transactions.create!(account: @account, category: cats[2], date_first: Date.current, date_next: Date.current, frequency: "monthly", amount: -500)
    parent = @plan.scheduled_transactions.create!(account: @account, date_first: Date.current, date_next: Date.current, frequency: "monthly", amount: -600)
    line = parent.scheduled_sub_transactions.create!(category: cats[1], amount: -600)
    view = @plan.saved_views.create!(name: "Mine")
    view.saved_view_categories.create!(category: cats[0])
    view.saved_view_categories.create!(category: @dest)
    only = @plan.saved_views.create!(name: "Only gone")
    only.saved_view_categories.create!(category: cats[3])
    # An earlier move between the deleted category and its replacement.
    MoneyMovement.create!(budget: @plan, money_movement_group: @plan.money_movement_groups.create!(group_created_at: Time.current, month: @month, performed_by_user: @user),
      month: @month, moved_at: Time.current, performed_by_user: @user, from_category: cats[0], to_category: @dest, amount: 100)
    moves_before = @plan.money_movements.order(:id).map(&:attributes)

    ids = cats.map(&:id)
    assert_equal 4, CategoryRemoval.impact(@group.categories.not_deleted.to_a)[:categories], "the hidden category is counted"
    get edit_users_budget_category_group_path(@plan.public_id, @group.public_id)
    assert_select "#dlg-delete-group", text: /All 4 categories in the group AUD Temp/
    totals_before = month_totals(ids + [ @dest.id ])
    rta_before = rta
    balance_before = @account.reload.balance

    delete_group(@group, digest: digest_of_page, replacement_id: @dest.public_id)
    assert_redirected_to users_budget_path(@plan.public_id)

    assert_equal totals_before, month_totals([ @dest.id ]), "assigned and activity add up month by month"
    assert_equal rta_before, rta
    assert_equal balance_before, @account.reload.balance
    assert_stored_equals_fresh
    assert_equal [ @dest.id ], Transaction.not_deleted.where(category_id: ids + [ @dest.id ]).distinct.pluck(:category_id)
    assert_equal [ @dest.id, @dest.id ], split.sub_transactions.order(:id).pluck(:category_id)
    assert_equal @dest.id, sched.reload.category_id
    assert_equal @dest.id, line.reload.category_id
    assert_equal [ "NEED", 7_000 ], [ @dest.reload.goal_type, @dest.goal_target ], "the replacement keeps its own target"
    assert MonthCategory.find_by!(category_id: @dest.id, month: last).snoozed
    assert_equal moves_before, @plan.money_movements.order(:id).first(moves_before.size).map(&:attributes), "earlier moves keep the deleted category"
    assert_equal [ [ @dest.id ] ], view.reload.saved_view_categories.pluck(:category_id).then { |x| [ x.uniq ] }
    assert_equal [ @dest.id ], only.reload.saved_view_categories.pluck(:category_id)
    assert_equal 0, SavedViewCategory.where(category_id: ids).count
    assert cats.all? { |c| c.reload.deleted? }
    assert @group.reload.deleted?
    assert_equal 0, MonthCategory.where(category_id: ids).count
    assert_equal 0, Transaction.not_deleted.where(category_id: ids).count

    get moves_users_budget_path(@plan.public_id)
    assert_select "td[data-label=Move]", text: "Moved: deleted category to AUD Dest"
    assert_select "td[data-label=Move]", text: /Assigned: deleted category/
  end

  test "[unverified] card spending in the deleted categories: stored values equal a fresh calculation after the merge" do
    card = Account.open!(budget: @plan, attributes: { "name" => "Card", "type" => "creditCard", "balance" => 0 })
    source = @group.categories.create!(budget: @plan, name: "Cards")
    MonthAssignment.set!(budget: @plan, category: source, month: @month, amount: 2_000, user: @user)
    MonthAssignment.set!(budget: @plan, category: @dest, month: @month, amount: 1_000, user: @user)
    spend(source, -3_500, account: card)
    spend(@dest, -700, account: card)
    spend(source, -200)
    delete_group(@group, digest: digest_for_group, replacement_id: @dest.public_id)
    assert_redirected_to users_budget_path(@plan.public_id)
    assert_stored_equals_fresh
    row = MonthCategory.find_by!(category_id: @dest.id, month: @month)
    assert_equal [ 3_000, -4_400, -4_200 ], [ row.budgeted, row.activity, row.credit_activity ]
  end

  test "the form's digest refuses when the impact changed meanwhile, and nothing is written" do
    category = @group.categories.create!(budget: @plan, name: "Moving target")
    spend(category, -1_000)
    get edit_users_budget_category_path(@plan.public_id, category.public_id)
    digest = digest_of_page
    spend(category, -500)
    before = snapshot(category)
    delete_category(category, digest: digest, replacement_id: @dest.public_id)
    assert_response :unprocessable_entity
    assert_select ".plan-settings__errors li", text: "This changed while you were looking at it. Review and try again."
    assert_select "select#removal_replacement_id option[selected]", text: "AUD Keep: AUD Dest", count: 1
    assert_select "#dlg-delete-category button[type=submit]:not([disabled])", count: 1
    assert_select "section#removal[data-dialog-open-on-load=dlg-delete-category]", count: 1
    assert_equal before, snapshot(category)
    assert_not category.reload.deleted?
    delete_category(category, replacement_id: @dest.public_id)
    assert_response :unprocessable_entity, "a missing digest is refused too"
    delete_category(category, digest: digest_of_page, replacement_id: @dest.public_id)
    assert_redirected_to users_budget_path(@plan.public_id)
    assert category.reload.deleted?
  end

  test "an assigned amount that changed after the form was shown refuses the confirmation" do
    category = @group.categories.create!(budget: @plan, name: "Edited elsewhere")
    MonthAssignment.set!(budget: @plan, category: category, month: @month, amount: 12_000, user: @user)
    digest = digest_for_group
    MonthAssignment.set!(budget: @plan, category: category, month: @month, amount: 13_000, user: @user)
    delete_group(@group, digest: digest, return_assigned: "1")
    assert_response :unprocessable_entity
    assert_not @group.reload.deleted?
    assert_equal 13_000, MonthCategory.find_by!(category_id: category.id, month: @month).budgeted
  end

  test "refused replacements: hidden, deleted, internal, payment, another plan, hidden group and itself" do
    card = Account.open!(budget: @plan, attributes: { "name" => "Card", "type" => "creditCard", "balance" => 0 })
    source = @group.categories.create!(budget: @plan, name: "Source")
    spend(source, -1_000)
    hidden = @dest_group.categories.create!(budget: @plan, name: "Hidden", hidden: true)
    gone = @dest_group.categories.create!(budget: @plan, name: "Gone", deleted: true)
    hidden_group = @plan.category_groups.create!(name: "Hid", hidden: true)
    in_hidden = hidden_group.categories.create!(budget: @plan, name: "In hidden group")
    internal = @plan.categories.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
    theirs = users(:two).budgets.create!(name: "Theirs").then { |b| b.category_groups.create!(name: "T").categories.create!(budget: b, name: "X") }
    before = snapshot(source)
    [ hidden, gone, internal, card.payment_category, in_hidden, source ].each do |bad|
      assert_raises(CategoryRemoval::Blocked) { CategoryRemoval.delete_category!(source, replacement: bad) }
      delete_category(source, digest: digest_for_category(source), replacement_id: bad.public_id)
      assert_response :unprocessable_entity
      assert_equal before, snapshot(source)
    end
    assert_raises(CategoryRemoval::Blocked) { CategoryRemoval.delete_category!(source, replacement: theirs) }
    delete_category(source, digest: digest_for_category(source), replacement_id: theirs.public_id)
    assert_response :unprocessable_entity
    assert_select ".plan-settings__errors li", text: "Choose a replacement from the list."
    assert_select "#dlg-delete-category button[type=submit][disabled]", count: 1
    assert_select "select#removal_replacement_id option[selected]", count: 0
    assert_equal before, snapshot(source)
    # A replacement inside the deleted group is refused too.
    sibling = @group.categories.create!(budget: @plan, name: "Sibling")
    delete_group(@group, digest: digest_for_group, replacement_id: sibling.public_id)
    assert_response :unprocessable_entity
    assert_not @group.reload.deleted?
  end

  test "payment and internal categories and groups cannot be deleted" do
    card = Account.open!(budget: @plan, attributes: { "name" => "Card", "type" => "creditCard", "balance" => 0 })
    internal = @plan.categories.find_by!(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
    [ card.payment_category, internal ].each do |category|
      assert_raises(CategoryRemoval::Blocked) { CategoryRemoval.delete_category!(category) }
    end
    assert_raises(CategoryRemoval::Blocked) { CategoryRemoval.delete_group!(card.payment_category.category_group) }
  end

  test "another user's group and category ids are not found" do
    theirs_plan = users(:two).budgets.create!(name: "Theirs")
    group = theirs_plan.category_groups.create!(name: "Not yours")
    category = group.categories.create!(budget: theirs_plan, name: "Neither")
    delete users_budget_category_group_path(theirs_plan.public_id, group.public_id)
    assert_response :not_found
    delete users_budget_category_path(theirs_plan.public_id, category.public_id)
    assert_response :not_found
    delete users_budget_category_path(@plan.public_id, category.public_id)
    assert_response :not_found
    delete users_budget_category_group_path(@plan.public_id, group.public_id)
    assert_response :not_found
    assert_not group.reload.deleted?
    assert_not category.reload.deleted?
  end

  test "a target never blocks, and the deleted category's target is not copied" do
    category = @group.categories.create!(budget: @plan, name: "Saving", goal_type: "NEED", goal_target: 50_000)
    @dest.update!(goal_type: "NEED", goal_target: 9_000)
    delete_category(category, digest: digest_for_category(category))
    assert_redirected_to users_budget_path(@plan.public_id)
    assert category.reload.deleted?
    assert_equal 9_000, @dest.reload.goal_target
    other = @group.categories.create!(budget: @plan, name: "Saving 2", goal_type: "NEED", goal_target: 4_000)
    spend(other, -100)
    delete_category(other, digest: digest_for_category(other), replacement_id: @dest.public_id)
    assert_equal [ "NEED", 9_000 ], [ @dest.reload.goal_type, @dest.goal_target ]
  end

  test "a loan pairing ends, and a view left empty goes, when there is no replacement" do
    loan = Account.open!(budget: @plan, attributes: { "name" => "Car loan", "type" => "autoLoan", "balance" => 0, "paired_category_id" => @group.categories.create!(budget: @plan, name: "Car").id })
    paired = Category.find(loan.paired_category_id)
    delete_category(paired, digest: digest_for_category(paired))
    assert_nil loan.reload.paired_category_id
    view = @plan.saved_views.create!(name: "Doomed")
    other = @group.categories.create!(budget: @plan, name: "Other")
    view.saved_view_categories.create!(category: other)
    delete_category(other, digest: digest_for_category(other))
    assert_not SavedView.exists?(view.id), "a view left with no category goes with it"
  end

  private
    def delete_group(group, digest: nil, **params)
      delete users_budget_category_group_path(@plan.public_id, group.public_id), params: { impact_digest: digest }.merge(params).compact
    end

    def delete_category(category, digest: nil, **params)
      delete users_budget_category_path(@plan.public_id, category.public_id), params: { impact_digest: digest }.merge(params).compact
    end

    def digest_of_page
      css_select("input[name=impact_digest]").first["value"]
    end

    def digest_for_group = CategoryRemoval.digest(@group.categories.not_deleted.to_a)
    def digest_for_category(category) = CategoryRemoval.digest([ category ])

    def rta
      MonthSerializer.new(@plan.reload, @month).as_json.fetch(:to_be_budgeted)
    end

    def spend(category, amount, account: @account, date: Date.current)
      payee = @plan.payees.find_or_create_by!(name: "Shop")
      txn = @plan.transactions.create!(account: account, payee: payee, category: category, date: date, amount: amount, cleared: "cleared", approved: true)
      txn.apply_amounts!(+1)
    end

    def month_totals(ids)
      MonthCategory.where(category_id: ids).group(:month).pluck(:month, Arel.sql("SUM(budgeted)"), Arel.sql("SUM(activity)"), Arel.sql("SUM(credit_activity)"))
        .to_h { |month, *sums| [ month, sums ] }
    end

    # Every stored month row equals what the live rows add up to, and every
    # account balance equals its transactions.
    def assert_stored_equals_fresh
      fresh = Hash.new { |h, k| h[k] = [ 0, 0 ] }
      Transaction.not_deleted.includes(:account, :sub_transactions).each do |t|
        lines = t.sub_transactions.not_deleted.any? ? t.sub_transactions.not_deleted.map { |s| [ s.category_id, s.amount ] } : [ [ t.category_id, t.amount ] ]
        lines.each do |category_id, amount|
          next if category_id.nil?

          entry = fresh[[ category_id, t.date.beginning_of_month ]]
          entry[0] += amount
          entry[1] += amount if t.account.credit?
        end
      end
      stored = MonthCategory.where.not(activity: 0).or(MonthCategory.where.not(credit_activity: 0)).to_h { |r| [ [ r.category_id, r.month ], [ r.activity, r.credit_activity ] ] }
      assert_equal fresh.reject { |_, v| v == [ 0, 0 ] }, stored
      @plan.accounts.each { |a| assert_equal Transaction.not_deleted.where(account_id: a.id).sum(:amount), a.reload.balance }
    end

    def snapshot(category)
      [ @group.reload.attributes, category.reload.attributes, MonthCategory.where(category_id: category.id).order(:month).map(&:attributes),
        @plan.money_movements.order(:id).map(&:attributes), Transaction.order(:id).map(&:attributes), @account.reload.balance, rta ]
    end
end
