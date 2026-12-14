require "test_helper"

# #59 VIEW-04 Display Options and VIEW-05 Hide Amounts: the server-rendered
# parts. Browser behavior is in test/system/display_options_system_test.rb.
class DisplayOptionsTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    sign_in_as(@user)
    @plan = PlanLifecycle.create_plan(@user, name: "Display plan")
  end

  test "the plan menu ends with Display Options and Hide Amounts, wired to the shell controllers" do
    get users_budget_path(@plan.public_id)
    assert_response :success
    assert_select "ul#plan-menu > li:nth-last-child(3)[role=separator]"
    assert_select "ul#plan-menu > li:nth-last-child(2) button[role=menuitem][data-dialog-id=display-options-dialog]" \
                  "[data-action='display-options#open dialog#open menu#choose']", "Display Options"
    assert_select "ul#plan-menu > li:last-child button[role=menuitem][data-dialog-id=hide-amounts-dialog]" \
                  "[data-amount-privacy-target=toggle][data-action='amount-privacy#toggle menu#choose']", "Hide Amounts"
    assert_select "body[data-controller~=dialog][data-controller~=display-options][data-controller~=amount-privacy]"
  end

  test "Display Options offers the reference choices with Cancel and Apply" do
    get users_budget_path(@plan.public_id)
    assert_select "dialog#display-options-dialog[aria-labelledby=display-options-title][data-amount-privacy-ignore]" do
      assert_select "h2#display-options-title", "Display Options"
      assert_select "fieldset", 3
      assert_select "fieldset:nth-of-type(1) legend", "Theme"
      assert_select "fieldset:nth-of-type(1) input[type=radio][name=display_theme]", 3
      %w[Default Dark Match\ System].each { |label| assert_select "fieldset:nth-of-type(1) label", text: label }
      assert_select "fieldset:nth-of-type(2) legend", "Progress Bars"
      assert_select "fieldset:nth-of-type(2) input[name=display_bars][value=on]"
      assert_select "fieldset:nth-of-type(2) input[name=display_bars][value=off]"
      assert_select "fieldset:nth-of-type(3) legend", "Balance Style"
      assert_select "fieldset:nth-of-type(3) label", text: /Differentiate Without Color/
      assert_select "fieldset:nth-of-type(3) [data-balance-style-sample=alternative] .status-pill", 3
      assert_select ".dialog__footer button", 2
      assert_select ".dialog__footer button[data-action='dialog#dismiss']", "Cancel"
      assert_select ".dialog__footer button[data-action='dialog#confirm']", "Apply"
    end
  end

  test "the Hide Amounts warning says amount edits are not saved and starts on Cancel" do
    get users_budget_path(@plan.public_id)
    assert_select "dialog#hide-amounts-dialog.dialog--warning[role=alertdialog][aria-describedby=hide-amounts-body]" do
      assert_select "h2", "Hide Amounts"
      assert_select "#hide-amounts-body", /While amounts are hidden, amount edits are not saved\./
      assert_select "button[data-dialog-close]", "Cancel"
      assert_select "button[data-action='dialog#confirm']", "Continue"
    end
  end

  test "the plan's currency format is handed to the masking controller" do
    @plan.update!(currency_format: CurrencyFormat.default.storage_json.merge(
      "decimal_separator" => ",", "group_separator" => ".", "currency_symbol" => "€", "decimal_digits" => 2))
    get users_budget_path(@plan.public_id)
    assert_select "body[data-amount-privacy-symbol-value='€'][data-amount-privacy-decimal-value=','][data-amount-privacy-group-value='.'][data-amount-privacy-digits-value='2']"
  end

  test "both layouts apply the remembered display choices before the stylesheet" do
    [ users_budget_path(@plan.public_id), users_budgets_path ].each do |path|
      get path
      html = response.body
      sheet = html.index('rel="stylesheet"')
      %w[budgetify.theme budgetify.balanceStyle budgetify.tableBars budgetify.hideAmounts].each do |key|
        script = html.index("getItem(\"#{key}\")")
        assert script, "#{path}: #{key} not read"
        assert_operator script, :<, sheet, "#{path}: #{key} read after the stylesheet"
      end
      assert_match(/setAttribute\("data-theme"/, html)
      assert_match(/setAttribute\("data-hide-amounts", "on"\)/, html)
    end
  end
end
