require "test_helper"

# Plan list, creation, settings and Fresh Start pages (issue #54).
class PlanSettingsUiTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    sign_in_as(@user)
    @plan = @user.budgets.create!(name: "Household")
  end

  test "deleted plans stay out of navigation even after failed creation" do
    removed = @user.budgets.create!(name: "Removed", deleted: true)

    get users_budgets_path(new: 1, from_plan: removed.public_id)
    assert_response :success
    assert_select ".budget-selection-name", "Household"
    assert_not_includes response.body, removed.public_id

    post users_budgets_path, params: { budget: { name: "" }, from_plan: removed.public_id }
    assert_response :unprocessable_entity
    assert_not_includes response.body, removed.public_id

    get users_budget_path(@plan.public_id)
    assert_response :success
    assert_select "#plan-menu a[href=?]", users_budget_path(removed.public_id), count: 0
  end

  test "owned deleted plans reject direct reads and writes without changing persisted state" do
    @plan.update!(deleted: true)
    id = @plan.public_id
    original = @plan.reload.attributes

    [ users_budget_path(id), settings_users_budget_path(id), moves_users_budget_path(id),
      users_budget_export_path(id) ].each do |path|
      get path
      assert_response :not_found
    end

    assert_no_difference [ -> { Budget.count }, -> { Account.count }, -> { @user.reload.server_knowledge } ] do
      patch users_budget_path(id), params: { budget: { name: "Renamed", date_format: "YYYY-MM-DD" } }
      assert_response :not_found
      post fresh_start_users_budget_path(id)
      assert_response :not_found
      post users_budget_accounts_path(id), params: { account: { name: "Blocked", account_type: "checking" } }
      assert_response :not_found
    end
    assert_equal original, @plan.reload.attributes
  end

  test "View All Plans lists owned plans only and offers a new plan form" do
    users(:two).budgets.create!(name: "Not mine")

    get users_budgets_path

    assert_response :success
    assert_select ".budget-selection-name", "Household"
    assert_select ".budget-selection-name", text: "Not mine", count: 0
    assert_select "form[action=?] input[name='budget[name]']", users_budgets_path
  end

  test "creating a plan opens exactly that plan with default categories and no accounts" do
    assert_difference -> { @user.budgets.count }, 1 do
      post users_budgets_path, params: { budget: { name: "Trip" } }
    end
    created = @user.budgets.find_by!(name: "Trip")
    assert_redirected_to users_budget_path(created.public_id)
    follow_redirect!
    assert_select ".app-shell-plan-name", "Trip"
    assert_select ".app-shell-empty", "No accounts yet."
    assert_equal 0, created.accounts.count
    assert_equal PlanLifecycle::DEFAULT_CATEGORY_GROUPS.values.flatten.size, created.categories.where(internal: false).count
  end

  test "creating a plan with a blank name shows an error and creates nothing" do
    assert_no_difference -> { Budget.count } do
      post users_budgets_path, params: { budget: { name: "  " } }
    end
    assert_response :unprocessable_entity
    assert_select "#new_plan_error", "The plan name is required."
    assert_select "input[aria-invalid=true][aria-describedby~=new_plan_error]"
  end

  test "settings page shows the saved values, a Cancel link and the Fresh Start dialog" do
    get settings_users_budget_path(@plan.public_id)

    assert_response :success
    assert_select "input#budget_name[value=?]", "Household"
    assert_select "select#budget_date_format option[selected]", "MM/DD/YYYY"
    assert_select "a.btn", text: "Cancel", href: users_budget_path(@plan.public_id)
    assert_select "dialog#dlg-fresh-start .dialog__facts li", /All accounts/
    assert_select "dialog#dlg-fresh-start", /private to you/
    assert_select "dialog#dlg-fresh-start", text: /card-payment/, count: 0
    assert_select "dialog#dlg-fresh-start .dialog__facts li", /credit card payments/
  end

  test "saving settings persists name, date format and currency format together" do
    patch users_budget_path(@plan.public_id), params: { budget: { name: "Renamed", date_format: "YYYY-MM-DD",
      currency_format: { iso_code: "CAD", currency_symbol: "$", symbol_first: "false", display_symbol: "true",
                         decimal_separator: ",", group_separator: ".", decimal_digits: "2" } } }

    assert_redirected_to settings_users_budget_path(@plan.public_id)
    @plan.reload
    assert_equal "Renamed", @plan.name
    assert_equal "YYYY-MM-DD", @plan.date_format
    assert_equal "-300,00$", @plan.currency_format.format_milliunits(-300_000)
    follow_redirect!
    assert_select "input#budget_name[value=?]", "Renamed"
    assert_select "select#cf_dec option[selected]", ","
  end

  test "blank settings name has an associated inline error without saving the other settings" do
    original_format = @plan.currency_format.as_json
    patch users_budget_path(@plan.public_id), params: { budget: { name: "  ", date_format: "YYYY-MM-DD" } }

    assert_response :unprocessable_entity
    assert_select ".field.field--invalid" do
      assert_select "#budget_name[aria-invalid=true][aria-describedby=plan_settings_name_error]"
      assert_select "#plan_settings_name_error", "The plan name is required."
    end
    @plan.reload
    assert_equal [ "Household", "MM/DD/YYYY", original_format ], [ @plan.name, @plan.date_format, @plan.currency_format.as_json ]
  end

  test "invalid settings save nothing and keep what was typed" do
    patch users_budget_path(@plan.public_id), params: { budget: { name: "Typed name", date_format: "YY-M-D",
      currency_format: { iso_code: "usd", decimal_digits: "9" } } }

    assert_response :unprocessable_entity
    assert_select ".plan-settings__errors li", minimum: 3
    assert_select "input#budget_name[value=?]", "Typed name"
    @plan.reload
    assert_equal "Household", @plan.name
    assert_equal "MM/DD/YYYY", @plan.date_format
    assert_equal CurrencyFormat.default.as_json, @plan.currency_format.as_json
  end

  test "Fresh Start uses the supplied name, archives the original and opens the new plan" do
    @plan.accounts.create!(name: "Checking", type: "checking")

    assert_difference -> { @user.budgets.count }, 1 do
      post fresh_start_users_budget_path(@plan.public_id), params: { budget: { name: "  Household fresh  " } }
    end

    fresh = @user.budgets.where.not(id: @plan.id).sole
    assert_redirected_to users_budget_path(fresh.public_id)
    assert_equal "Household fresh", fresh.name
    assert_equal PlanLifecycle.archived_name("Household"), @plan.reload.name
    assert_equal [ "Checking" ], fresh.accounts.pluck(:name)
  end

  test "Fresh Start refuses a missing, blank, or invalid name without archiving the plan" do
    before = @plan.attributes
    [ {}, { budget: { name: "   " } }, { budget: { name: "bad\u0000name" } }, { budget: { name: [ "x" ] } } ].each do |parameters|
      assert_no_difference -> { @user.budgets.count } do
        post fresh_start_users_budget_path(@plan.public_id), params: parameters
      end
      assert_response :unprocessable_entity
      assert_select ".plan-settings__errors[role=alert]"
      assert_equal before, @plan.reload.attributes
    end
  end

  test "malformed or control-character names are rejected without a 500" do
    assert_no_difference -> { Budget.count } do
      post users_budgets_path, params: { budget: "text" }
      assert_response :unprocessable_entity
      post users_budgets_path, params: { budget: { name: "bad\u0000name" } }
      assert_response :unprocessable_entity
      post users_budgets_path, params: { budget: { name: [ "x" ] } }
      assert_response :unprocessable_entity
    end
    patch users_budget_path(@plan.public_id), params: { budget: { name: "tab\tname" } }
    assert_response :unprocessable_entity
    patch users_budget_path(@plan.public_id), params: { budget: "text" }
    assert_response :unprocessable_entity
    assert_equal "Household", @plan.reload.name
  end

  test "Fresh Start that cannot carry a scheduled transaction shows why and changes nothing" do
    gone = @plan.accounts.create!(name: "Gone", type: "checking")
    @plan.scheduled_transactions.create!(account: gone, date_first: Date.current, date_next: Date.current, frequency: "monthly", amount: -1000)
    gone.update!(deleted: true)

    assert_no_difference -> { Budget.count } do
      post fresh_start_users_budget_path(@plan.public_id), params: { budget: { name: "Fresh plan" } }
    end
    assert_response :unprocessable_entity
    assert_select ".plan-settings__errors", /nothing changed/
    assert_select ".app-shell .app-shell-sidebar"
    assert_select "header.app-shell-header h1.app-shell-page-title", "Household"
    assert_select "title", "Plan settings"
    assert_select ".plan-settings__errors[tabindex='-1'][data-controller='focus'][role='alert']"
    assert_equal "Household", @plan.reload.name
  end

  test "a hostile currency symbol is saved as text and rendered escaped" do
    patch users_budget_path(@plan.public_id), params: { budget: { name: "Household", date_format: "MM/DD/YYYY",
      currency_format: { iso_code: "USD", currency_symbol: "<b>\"", symbol_first: "true", display_symbol: "true",
                         decimal_separator: ".", group_separator: ",", decimal_digits: "2" } } }
    assert_redirected_to settings_users_budget_path(@plan.public_id)
    assert_equal "<b>\"", @plan.reload.currency_format.currency_symbol

    get settings_users_budget_path(@plan.public_id)
    assert_response :success
    assert_not_includes response.body, "value=\"<b>"
    assert_includes response.body, "value=\"&lt;b&gt;&quot;\""
    assert_select "input#cf_symbol[value=?]", "<b>\""
  end

  test "Fresh Start carries a credit card payment schedule instead of blocking it" do
    checking = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 0 })
    visa = Account.open!(budget: @plan, attributes: { "name" => "Visa", "type" => "creditCard", "balance" => 0 })
    payment = @plan.categories.find_by!(payment_account_id: visa.id)
    @plan.scheduled_transactions.create!(account: checking, category: payment, transfer_account: visa,
      date_first: Date.current, date_next: Date.current, frequency: "monthly", amount: -15_000)

    post fresh_start_users_budget_path(@plan.public_id), params: { budget: { name: "Fresh plan" } }

    fresh = @user.budgets.where.not(id: @plan.id).sole
    assert_redirected_to users_budget_path(fresh.public_id)
    carried = fresh.scheduled_transactions.sole
    assert_equal fresh.categories.find_by!(payment_account_id: fresh.accounts.find_by!(name: "Visa").id).id, carried.category_id
  end

  test "another user's plan is a 404 for settings, update and Fresh Start" do
    other = users(:two).budgets.create!(name: "Theirs")

    get settings_users_budget_path(other.public_id)
    assert_response :not_found
    patch users_budget_path(other.public_id), params: { budget: { name: "Mine" } }
    assert_response :not_found
    assert_no_difference -> { Budget.count } do
      post fresh_start_users_budget_path(other.public_id)
    end
    assert_response :not_found
    assert_equal "Theirs", other.reload.name
  end
end
