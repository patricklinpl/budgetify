require "test_helper"

# #403: duplicate names are refused by the app's forms, with YNAB's messages.
# [reference] messages come from fixtures/undocumented/: accounts/rename_account/
# {duplicate_name_save,empty_name}.json, categories/rename_category/
# {duplicate_name,empty_name}.json, categories/add_category/{duplicate_name,
# empty_name}.json, categories/add_group/{duplicate_name,empty_name}.json,
# plan_settings/rename/empty_name.json and targets/validation/
# {empty_amount,zero_amount}.json. [inferred] adding an account follows the
# rename rule. Case, spaces, closed, hidden, deleted and unchanged-name
# behavior is [engineering]; YNAB's is [unverified]. The target message is
# [reference] for a monthly target and [inferred] for weekly and debt targets.
class DuplicateNamesTest < ActionDispatch::IntegrationTest
  ACCOUNT_TAKEN = "This account name already exists."
  CATEGORY_TAKEN = "A category with this name already exists in this group"
  GROUP_TAKEN = "This group name already exists"
  VARIANTS = [ "Taken", "taken", "TAKEN", "  tAkEn  " ].freeze

  setup do
    Rails.cache.clear
    @user = users(:one)
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @plan = @user.budgets.create!(name: "Household")
    @base = "/users/budgets/#{@plan.public_id}"
    @group = @plan.category_groups.create!(name: "Bills")
    @other_group = @plan.category_groups.create!(name: "Fun")
  end

  teardown { Rails.cache.clear }

  # Accounts, add

  test "adding an account with a taken name is refused in any case or spacing" do
    account("Taken")
    VARIANTS.each do |name|
      assert_no_difference -> { @plan.accounts.count } do
        add_account(name)
      end
      assert_field_error "account_name", ACCOUNT_TAKEN, kept: name.strip
    end
  end

  test "a closed account's name is taken and a deleted account's name is free" do
    closed = account("Closed one", closed: true)
    account("Gone", deleted: true)

    assert_no_difference -> { @plan.accounts.count } do
      add_account(closed.name.upcase)
    end
    assert_field_error "account_name", ACCOUNT_TAKEN

    assert_difference -> { @plan.accounts.count }, 1 do
      add_account("Gone")
    end
  end

  test "names fold case beyond ASCII" do
    account("Épargne")
    assert_no_difference -> { @plan.accounts.count } do
      add_account("épargne")
    end
  end

  # [engineering] NFC, Unicode spaces trimmed, case folded.
  test "a name that only differs in how an accent is encoded is taken, either way round" do
    composed = "Caf\u00E9"
    decomposed = "Cafe\u0301"
    [ [ composed, decomposed ], [ decomposed, composed ], [ composed, "CAFE\u0301" ] ].each do |existing, typed|
      row = account(existing)
      assert_no_difference -> { @plan.accounts.count } do
        add_account(typed)
      end
      assert_field_error "account_name", ACCOUNT_TAKEN
      row.destroy!
    end
  end

  test "a name with a leading non-breaking space is taken" do
    account("Trip")
    category("Trip")
    @plan.category_groups.create!(name: "Trip")
    name = "\u00A0Trip"

    assert_no_difference -> { @plan.accounts.count } do
      add_account(name)
    end
    assert_field_error "account_name", ACCOUNT_TAKEN
    assert_no_difference -> { @group.categories.count } do
      add_category(name)
    end
    assert_equal CATEGORY_TAKEN, flash[:category_error]
    assert_no_difference -> { @plan.category_groups.count } do
      add_group(name)
    end
    assert_equal GROUP_TAKEN, flash[:category_group_error]
  end

  # [engineering] never a 500, whichever layer refuses it.
  test "a name that is not valid UTF-8 is refused without an exception" do
    account("Taken")
    assert_not NameCheck.taken?(@plan.accounts, "Bad \xFF name".b)
    assert_no_difference -> { @plan.accounts.count } do
      post "#{@base}/accounts", params: "account[name]=Bad%FFname&account[type]=checking&account[balance]=0",
        headers: { "Content-Type" => "application/x-www-form-urlencoded" }
    end
    assert_includes [ 400, 422 ], response.status
  end

  test "another plan's account names do not matter" do
    other = @user.budgets.create!(name: "Second")
    other.accounts.create!(name: "Taken", type: "checking")

    assert_difference -> { @plan.accounts.count }, 1 do
      add_account("Taken")
    end
  end

  test "an empty account name reads as required when adding" do
    [ "", "   " ].each do |name|
      assert_no_difference -> { @plan.accounts.count } do
        add_account(name)
      end
      assert_field_error "account_name", "The account name is required."
    end
  end

  test "other account name problems keep their message" do
    add_account("x" * 101)
    assert_field_error "account_name", "Enter an account name of up to 100 characters, without control characters."
  end

  # Accounts, edit

  test "renaming an account to a taken name is refused, including a closed account's" do
    account("Taken", closed: true)
    mine = account("Mine")
    VARIANTS.each do |name|
      edit_account(mine, name)
      assert_field_error "account_name", ACCOUNT_TAKEN, kept: name.strip
      assert_equal "Mine", mine.reload.name
    end
  end

  test "an empty account name reads as required when editing" do
    mine = account("Mine")
    edit_account(mine, "  ")
    assert_field_error "account_name", "The account name is required."
    assert_equal "Mine", mine.reload.name
  end

  test "a refusal of the note leaves a valid name unmarked" do
    mine = account("Mine")
    edit_account(mine, "Mine", note: "x" * 2001)

    assert_response :unprocessable_entity
    assert_only_refused "account_note", valid: "account_name"
    assert_nil mine.reload.note
  end

  test "a refusal of a loan's rate leaves a valid name unmarked" do
    add_loan("Car", pair_name: "Car payment")
    loan = @plan.accounts.find_by!(name: "Car")
    patch "#{@base}/accounts/#{loan.public_id}", params: { account: { name: "Car", rate: "abc" } }

    assert_response :unprocessable_entity
    assert_only_refused "account_rate", valid: "account_name"
  end

  test "an account can change the case of its own name and take a deleted name" do
    mine = account("Mine")
    account("Gone", deleted: true)

    edit_account(mine, "MINE")
    assert_response :redirect
    assert_equal "MINE", mine.reload.name

    edit_account(mine, "Gone")
    assert_response :redirect
    assert_equal "Gone", mine.reload.name
  end

  test "existing duplicate accounts still open, save unchanged and rename to a free name" do
    first = account("Checking")
    second = account("Checking")

    [ first, second ].each do |row|
      get "#{@base}/accounts/#{row.public_id}/edit"
      assert_response :success
      edit_account(row, "Checking", note: "still editable")
      assert_response :redirect
      assert_equal "still editable", row.reload.note
    end

    edit_account(second, "Checking two")
    assert_response :redirect
    assert_equal "Checking two", second.reload.name
  end

  # Loan and card accounts create a category or payee of their own

  test "a credit card account still opens with its payment category, and its name is then taken" do
    assert_difference -> { @plan.accounts.count }, 1 do
      add_account("Visa", type: "creditCard")
    end
    card = @plan.accounts.find_by!(name: "Visa")
    assert @plan.categories.exists?(payment_account_id: card.id)

    assert_no_difference -> { @plan.accounts.count } do
      add_account("visa", type: "creditCard")
    end
    assert_field_error "account_name", ACCOUNT_TAKEN
  end

  test "a loan account still opens with a new paired category and its payee" do
    assert_difference [ -> { @plan.accounts.count }, -> { @group.categories.count } ], 1 do
      add_loan("Car loan", pair_name: "Car")
    end
    loan = @plan.accounts.find_by!(name: "Car loan")
    assert_equal "Car", loan.paired_category.name
    assert @plan.payees.where(transfer_account_id: loan.id).exists?
  end

  test "a loan's new category follows the category name rules of the chosen group" do
    category("Taken", hidden: true)
    VARIANTS.each do |name|
      assert_no_difference [ -> { @plan.accounts.count }, -> { @plan.categories.count } ] do
        add_loan("Car loan", pair_name: name)
      end
      assert_field_error "account_pair_name", CATEGORY_TAKEN, kept: name.strip
    end

    add_loan("Car loan", pair_name: " ")
    assert_field_error "account_pair_name", "The category name is required."

    assert_difference -> { @plan.accounts.count }, 1 do
      add_loan("Car loan", pair_name: "Taken", group: @other_group)
    end
  end

  # Categories, add

  test "adding a category with a name taken in its group is refused, hidden included" do
    category("Taken", hidden: true)
    VARIANTS.each do |name|
      assert_no_difference -> { @plan.categories.count } do
        add_category(name)
      end
      assert_equal CATEGORY_TAKEN, flash[:category_error]
      assert_equal name, flash[:category_name]
    end

    follow_redirect!
    assert_select "input[value=?]", VARIANTS.last
  end

  test "an empty category name reads as required when adding" do
    assert_no_difference -> { @plan.categories.count } do
      add_category("  ")
    end
    assert_equal "The category name is required.", flash[:category_error]
  end

  test "a category name is free in another group, when deleted, and in another plan" do
    category("Taken", group: @other_group)
    category("Taken", deleted: true)
    other = @user.budgets.create!(name: "Second")
    other.category_groups.create!(name: "Bills").categories.create!(budget: other, name: "Taken")

    assert_difference -> { @group.categories.count }, 1 do
      add_category("Taken")
    end
    assert_redirected_to @base
  end

  test "payment and internal categories are not compared" do
    card = account("Visa", type: "creditCard")
    @group.categories.create!(budget: @plan, name: "Paired", payment_account_id: card.id)
    @group.categories.create!(budget: @plan, name: "System", internal: true)

    %w[Paired System].each do |name|
      assert_difference -> { @group.categories.count }, 1 do
        add_category(name)
      end
    end
  end

  # Categories, rename

  test "renaming a category to a name taken in its group is refused, hidden included" do
    category("Taken", hidden: true)
    mine = category("Mine")
    VARIANTS.each do |name|
      rename_category(mine, name)
      assert_response :unprocessable_entity
      assert_select ".plan-settings__errors li", CATEGORY_TAKEN
      assert_select "input#category_name[value=?]", name.strip
      assert_equal "Mine", mine.reload.name
    end
  end

  test "an empty category name reads as required when renaming" do
    mine = category("Mine")
    rename_category(mine, "   ")
    assert_response :unprocessable_entity
    assert_select ".plan-settings__errors li", "The category name is required."
    assert_equal "Mine", mine.reload.name
  end

  test "a too long category name keeps its message" do
    mine = category("Mine")
    rename_category(mine, "x" * 101)
    assert_select ".plan-settings__errors li", "Enter a name up to 100 characters."
  end

  test "a category can take a name from another group or from a deleted row, and recase its own" do
    category("Elsewhere", group: @other_group)
    category("Gone", deleted: true)
    mine = category("Mine")

    [ "Elsewhere", "Gone", "GONE" ].each do |name|
      rename_category(mine, name)
      assert_redirected_to @base
      assert_equal name, mine.reload.name
    end
  end

  test "existing duplicate categories still open, save unchanged and rename to a free name" do
    first = category("Rent")
    second = category("Rent")

    [ first, second ].each do |row|
      get "#{@base}/categories/#{row.public_id}/edit"
      assert_response :success
      patch "#{@base}/categories/#{row.public_id}", params: { category: { name: "Rent", hidden: "true" } }
      assert_redirected_to @base
      assert row.reload.hidden
    end

    rename_category(second, "Rent two")
    assert_redirected_to @base
    assert_equal "Rent two", second.reload.name
  end

  # Category groups

  test "a taken group name is refused in any case or spacing" do
    @plan.category_groups.create!(name: "Taken")
    VARIANTS.each do |name|
      assert_no_difference -> { @plan.category_groups.count } do
        add_group(name)
      end
      assert_equal GROUP_TAKEN, flash[:category_group_error]
      assert_equal name, flash[:category_group_name]
    end
  end

  test "a hidden group's name is taken, a deleted group's and another plan's are free" do
    @plan.category_groups.create!(name: "Tucked", hidden: true)
    @plan.category_groups.create!(name: "Gone", deleted: true)
    @user.budgets.create!(name: "Second").category_groups.create!(name: "Theirs")

    assert_no_difference -> { @plan.category_groups.count } do
      add_group("tucked")
    end
    %w[Gone Theirs].each do |name|
      assert_difference -> { @plan.category_groups.count }, 1 do
        add_group(name)
      end
    end
  end

  test "an empty group name reads as required" do
    add_group("  ")
    assert_equal "The group name is required.", flash[:category_group_error]
  end

  # Plan name

  test "an empty plan name reads as required when creating and renaming" do
    [ "", "   " ].each do |name|
      assert_no_difference -> { Budget.count } do
        post users_budgets_path, params: { budget: { name: name } }
      end
      assert_select "#new_plan_error", "The plan name is required."
      assert_select "input[aria-invalid=true][aria-describedby~=new_plan_error]"

      patch @base, params: { budget: { name: name } }
      assert_response :unprocessable_entity
      assert_select ".plan-settings__errors li", "The plan name is required."
      assert_equal "Household", @plan.reload.name
    end
  end

  test "a too long plan name keeps its message" do
    long = "x" * 101
    patch @base, params: { budget: { name: long } }
    assert_select ".plan-settings__errors li", "Enter a plan name of up to 100 characters."
    post users_budgets_path, params: { budget: { name: long } }
    assert_select "#new_plan_error", "Enter a plan name of up to 100 characters."
  end

  test "another plan's name can be reused" do
    @user.budgets.create!(name: "Second")
    patch @base, params: { budget: { name: "Second", date_format: "MM/DD/YYYY" } }
    assert_select ".plan-settings__errors li", { text: /plan name/, count: 0 }
  end

  # Target amount

  test "an empty, zero or negative target amount reads as YNAB's message and saves nothing" do
    mine = category("Mine")
    [ "", "   ", "$", "0", "0.00", "5-5", "-10" ].each do |text|
      %w[monthly weekly].each do |cadence|
        set_target(mine, text, cadence: cadence)
        assert_response :unprocessable_entity
        assert_select "#target_amount-err", "Targets require a positive amount."
        assert_select "input#target_amount[aria-invalid=true][aria-describedby~=?][value=?]", "target_amount-err", text
        assert_not MonthlyTarget.any?(mine.reload)
      end
    end
  end

  test "other target amount problems keep their message" do
    mine = category("Mine")
    set_target(mine, "abc")
    assert_select "#target_amount-err", "Use numbers and + - * / only"
    set_target(mine, "1.234")
    assert_select "#target_amount-err", "Use at most 2 decimal places (whole cents)"
  end

  test "a hidden category takes the same target message" do
    set_target(category("Tucked", hidden: true), "0")
    assert_select "#target_amount-err", "Targets require a positive amount."
  end

  test "a deleted category has no target form" do
    set_target(category("Gone", deleted: true), "0")
    assert_response :not_found
  end

  test "saving an unchanged valid target still works" do
    mine = category("Mine")
    2.times do
      set_target(mine, "25")
      assert_response :redirect
    end
  end

  test "the target field words its empty refusal the same way in the browser" do
    get "#{@base}/categories/#{category("Mine").public_id}/target"
    assert_select ".field[data-field-empty-message-value=?] input#target_amount", "Targets require a positive amount."
  end

  # The two Add dialogs on the plan page.

  test "a refused Add Category Group dialog marks its field and links the escaped error" do
    name = %(Bills" onfocus="alert(1)<b>)
    @plan.category_groups.create!(name: name)
    add_group(name)
    follow_redirect!

    assert_select "input#category_group_name[aria-invalid=?][aria-describedby=?]", "true", "category_group_name-err"
    assert_select "input#category_group_name[value=?]", name
    assert_select "input#category_group_name[onfocus]", count: 0
    assert_select "#category_group_name-err.field__error[role=alert]", GROUP_TAKEN
  end

  test "a refused Add Category dialog marks only its own field and links the escaped error" do
    name = %(Rent" onfocus="alert(1)<b>)
    category(name)
    add_category(name)
    follow_redirect!

    id = "category_name_#{@group.public_id}"
    assert_select "input##{id}[aria-invalid=?][aria-describedby=?]", "true", "#{id}-err"
    assert_select "input##{id}[value=?]", name
    assert_select "input##{id}[onfocus]", count: 0
    assert_select "##{id}-err.field__error[role=alert]", CATEGORY_TAKEN
    assert_select "input#category_name_#{@other_group.public_id}[aria-invalid]", count: 0
    assert_select "input#category_group_name[aria-invalid]", count: 0
  end

  # The checks belong to the app's forms only.

  test "the v1 API still creates and updates duplicate accounts, categories and groups" do
    account("Taken")
    category("Taken")
    other_account = account("Other account")
    other_category = category("Other category")
    other_group = @plan.category_groups.create!(name: "Other group")
    api = "/v1/plans/#{@plan.public_id}"
    headers = { "Authorization" => "Bearer #{@user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!}" }

    post "#{api}/accounts", params: { account: { name: "Taken", type: "checking", balance: 0 } }, headers: headers, as: :json
    assert_response :created
    patch "#{api}/accounts/#{other_account.public_id}", params: { account: { name: "Taken" } }, headers: headers, as: :json
    assert_response :success
    assert_equal "Taken", other_account.reload.name

    post "#{api}/categories", params: { category: { name: "Taken", category_group_id: @group.public_id } }, headers: headers, as: :json
    assert_response :created
    patch "#{api}/categories/#{other_category.public_id}", params: { category: { name: "Taken" } }, headers: headers, as: :json
    assert_response :success
    assert_equal "Taken", other_category.reload.name

    post "#{api}/category_groups", params: { category_group: { name: "Bills" } }, headers: headers, as: :json
    assert_response :created
    patch "#{api}/category_groups/#{other_group.public_id}", params: { category_group: { name: "Bills" } }, headers: headers, as: :json
    assert_response :success
    assert_equal "Bills", other_group.reload.name
  end

  test "Fresh Start still copies a plan that holds duplicate names" do
    2.times do
      account("Checking")
      category("Rent")
    end
    assert_difference -> { @user.budgets.count }, 1 do
      PlanLifecycle.fresh_start(@plan)
    end
  end

  private
    def account(name, type: "checking", **attrs)
      @plan.accounts.create!(name: name, type: type, **attrs)
    end

    def category(name, group: @group, **attrs)
      group.categories.create!(budget: @plan, name: name, **attrs)
    end

    def add_account(name, type: "checking")
      post "#{@base}/accounts", params: { account: { name: name, type: type, balance: "0" } }
    end

    def add_loan(name, pair_name:, group: @group)
      post "#{@base}/accounts", params: { account: { name: name, type: "autoLoan", balance: "1000", rate: "5", payment: "100",
        pair: "new", pair_name: pair_name, pair_group: group.public_id } }
    end

    def edit_account(row, name, note: "")
      patch "#{@base}/accounts/#{row.public_id}", params: { account: { name: name, note: note } }
    end

    def add_category(name)
      post "#{@base}/category_groups/#{@group.public_id}/categories", params: { category: { name: name } }
    end

    def rename_category(row, name)
      patch "#{@base}/categories/#{row.public_id}", params: { category: { name: name } }
    end

    def add_group(name)
      post "#{@base}/category_groups", params: { category_group: { name: name } }
    end

    def set_target(row, text, cadence: "monthly")
      patch "#{@base}/categories/#{row.public_id}/target", params: { target: { amount: text, cadence: cadence, weekday: "1" } }
    end

    def assert_only_refused(id, valid:)
      assert_select "##{valid}"
      assert_select "##{valid}[aria-invalid]", count: 0
      assert_select "##{id}[aria-invalid=true]"
      links = css_select(".plan-settings__errors a")
      assert_equal [ "##{id}" ], links.map { |link| link["href"] }
      assert links.all? { |link| link.text.strip.present? }
    end

    def assert_field_error(id, message, kept: nil)
      assert_response :unprocessable_entity
      assert_select "##{id}[aria-invalid=true][aria-describedby~=?]", "#{id}-err"
      assert_select "##{id}-err.field__error:not([hidden])", message
      assert_select "input##{id}[value=?]", kept if kept
    end
end
