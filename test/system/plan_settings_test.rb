require "application_system_test_case"

# Browser checks for plan settings (issue #54): Cancel keeps the saved name,
# and Fresh Start only runs after confirmation.
class PlanSettingsSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = @user.budgets.create!(name: "Household")
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  test "PLAN-CANCEL-01 typing a different name then Cancel keeps the saved name" do
    visit settings_users_budget_path(@plan.public_id)
    install_input_log
    fill_in "Plan name", with: "Something else"
    settled_click_link "Cancel", name: "Cancel link"

    with_input_diagnostics("Cancel") { assert_current_path users_budget_path(@plan.public_id) }
    with_shell_diagnostics { assert_selector ".app-shell-plan-name", text: "Household" }
    assert_equal "Household", @plan.reload.name
    visit users_budgets_path
    assert_selector ".budget-selection-name", text: "Household"
  end

  test "PLAN-02 empty name shows an inline error and leaves all settings unchanged on Cancel and reload" do
    visit settings_users_budget_path(@plan.public_id)
    saved_date_format = @plan.date_format
    select "YYYY-MM-DD", from: "Date format"
    fill_in "Plan name", with: ""
    settled_click_button "Save settings"
    assert_selector ".field--invalid #plan_settings_name_error", exact_text: "The plan name is required."
    assert_selector '.field--invalid #budget_name[aria-invalid="true"][aria-describedby="plan_settings_name_error"]'
    assert_field "Plan name", with: ""
    assert_equal "YYYY-MM-DD", find_field("Date format").value
    assert_equal [ "Household", saved_date_format ], [ @plan.reload.name, @plan.date_format ]
    if ENV["PLAN_NAME_ERROR_PROOF"]
      save_screenshot(File.join(ENV.fetch("PLAN_NAME_ERROR_PROOF"), "plan-name-error-inline.png"))
    end

    settled_click_link "Cancel"
    assert_current_path users_budget_path(@plan.public_id)
    page.refresh
    assert_selector ".app-shell-plan-name", exact_text: "Household"
    if ENV["PLAN_NAME_ERROR_PROOF"]
      save_screenshot(File.join(ENV.fetch("PLAN_NAME_ERROR_PROOF"), "plan-name-error-cancel.png"))
    end
    visit settings_users_budget_path(@plan.public_id)
    assert_field "Plan name", with: "Household"
    assert_equal saved_date_format, find_field("Date format").value
    assert_no_selector "#plan_settings_name_error"
  end

  # Records clicks and dialog open/close with timestamps from page start, so a
  # failed Cancel leaves an event log instead of only "dialog still open".
  EVENT_LOG_JS = <<~JS
    window.__dialogLog = [];
    const stamp = (what) => window.__dialogLog.push(Math.round(performance.now()) + "ms " + what);
    ["showModal", "close"].forEach((name) => {
      const original = HTMLDialogElement.prototype[name];
      HTMLDialogElement.prototype[name] = function (...args) { stamp(name + " (open=" + this.open + ")"); return original.apply(this, args); };
    });
    document.addEventListener("click", (e) => stamp("click " + e.target.tagName + " '" + (e.target.textContent || "").trim().slice(0, 16) + "' ready=" + !!document.querySelector("[data-dialog-ready]")), true);
    document.addEventListener("submit", (e) => stamp("submit " + (e.target.getAttribute("action") || e.target.getAttribute("method"))), true);
  JS

  test "Fresh Start dialog Cancel creates nothing and Confirm creates the new plan" do
    visit settings_users_budget_path(@plan.public_id)
    assert_selector "[data-controller~=dialog][data-dialog-ready]"
    page.execute_script(EVENT_LOG_JS)
    install_input_log
    assert_no_difference -> { @user.budgets.count } do
      settled_click_button "Fresh Start…", name: "Fresh Start… (open)"
      with_input_diagnostics("Fresh Start…", "Cancel") { assert_selector "dialog[open] .dialog__title", text: "Start fresh" }
      within("dialog[open]") { settled_click_button "Cancel", name: "dialog Cancel" }
      assert page.has_no_selector?("dialog[open]"), "Cancel left the dialog open. Event log: #{page.evaluate_script('window.__dialogLog').inspect}"
      sleep 0.3
    end
    assert_current_path settings_users_budget_path(@plan.public_id)
    assert_equal "Household", @plan.reload.name

    settled_click_button "Fresh Start…"
    within("dialog[open]") { settled_click_button "Create fresh plan" }
    assert_text "Fresh Start created a new plan"
    assert_equal PlanLifecycle.archived_name("Household"), @plan.reload.name
    assert_equal 2, @user.budgets.count
  end

  test "Fresh Start exposes the archive and cancellation consequences as its accessible description" do
    visit settings_users_budget_path(@plan.public_id)
    assert_selector "[data-controller~=dialog][data-dialog-ready]"
    fill_in "Plan name", with: "Unsaved name"
    before = @plan.reload.attributes
    plan_ids = @user.budgets.order(:id).ids
    settled_click_button "Fresh Start…"
    assert_selector "#dlg-fresh-start[open] button:focus", exact_text: "Cancel"
    save_screenshot("fresh-start-description.png") if ENV["FRESH_START_DESCRIPTION_PROOF"]

    browser = page.driver.browser
    root = browser.execute_cdp("DOM.getDocument").fetch("root").fetch("nodeId")
    dialog = browser.execute_cdp("DOM.querySelector", nodeId: root, selector: "#dlg-fresh-start").fetch("nodeId")
    node = browser.execute_cdp("Accessibility.getPartialAXTree", nodeId: dialog, fetchRelatives: false).fetch("nodes").first
    archive_name = PlanLifecycle.archived_name("Household")
    assert_equal "dialog", node.dig("role", "value")
    assert_includes node.dig("name", "value"), 'Start fresh from "Household"?'
    assert_equal %(A new plan takes this plan's name. This plan stays, unchanged, as "#{archive_name}". Survives Cancel: nothing is created and this plan is unchanged.),
      node.dig("description", "value")

    within("#dlg-fresh-start") { settled_click_button "Cancel" }
    assert_no_selector "#dlg-fresh-start[open]"
    assert_selector "button[data-dialog-id=dlg-fresh-start]:focus"
    assert_field "Plan name", with: "Unsaved name"
    assert_equal before, @plan.reload.attributes
    assert_equal plan_ids, @user.budgets.order(:id).ids
    save_screenshot("fresh-start-description-cancelled.png") if ENV["FRESH_START_DESCRIPTION_PROOF"]
  end

  test "Fresh Start Cancel still closes the dialog with no script connected and submits nothing" do
    visit settings_users_budget_path(@plan.public_id)
    assert_selector "[data-controller~=dialog][data-dialog-ready]"
    page.execute_script(<<~JS)
      const section = document.querySelector("[data-controller~=dialog]");
      section.removeAttribute("data-controller");
      document.getElementById("dlg-fresh-start").showModal();
    JS
    assert_selector "dialog[open]"
    page.execute_script(EVENT_LOG_JS)
    install_input_log
    assert_no_difference -> { @user.budgets.count } do
      within("dialog[open]") { settled_click_button "Cancel", name: "dialog Cancel (no script)" }
      with_input_diagnostics("Cancel") do
        assert page.has_no_selector?("dialog[open]"), "Cancel left the dialog open with no script connected. Event log: #{page.evaluate_script('window.__dialogLog').inspect}"
      end
      sleep 0.3
    end
    assert_current_path settings_users_budget_path(@plan.public_id)
    assert_equal "Household", @plan.reload.name
  end
end
