require "application_system_test_case"

class SplitAmountPrivacySystemTest < ApplicationSystemTestCase
  setup do
    user = users(:one)
    @plan = PlanLifecycle.create_plan(user, name: "Split privacy proof")
    @account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    group = @plan.category_groups.create!(name: "Everyday")
    grocery = group.categories.create!(budget: @plan, name: "Pantry")
    dining = group.categories.create!(budget: @plan, name: "Dining")
    writer = TransactionWriter.new(@plan)
    @transaction = writer.persist_new!(writer.build("date" => Date.current.iso8601, "amount" => -30_000,
      "account_id" => @account.public_id, "subtransactions" => [ { "amount" => -20_000, "category_id" => grocery.public_id },
        { "amount" => -10_000, "category_id" => dining.public_id } ]))
    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    page.execute_script("try { localStorage.removeItem('budgetify.hideAmounts') } catch {}")
    visit edit_users_budget_account_transaction_split_path(@plan.public_id, @account.public_id, @transaction.public_id)
    assert_selector "[data-controller~=field][data-field-ready=true]", minimum: 6
    fill_in "split_rows_1_outflow", with: "5.00"
    fill_in "split_rows_0_memo", with: "Keep this draft memo"
  end

  teardown do
    page.execute_script("try { localStorage.removeItem('budgetify.hideAmounts') } catch {}")
  end

  test "Auto-Distribute cannot change a draft while amounts are hidden, and works after Unhide" do
    before = ledger
    hide_amounts
    assert_selector "#split_rows_1_outflow[readonly][data-amount-privacy-locked]"
    assert_no_selector "#split_rows_0_memo[readonly]"
    capture("hidden-distribute")
    assert_button "Auto-Distribute", disabled: true
    assert_text "Unhide amounts to change split amounts."
    assert_equal %w[30.00 20.00 5.00], draft_amounts
    assert_equal before, ledger

    unhide_amounts
    assert_button "Auto-Distribute", disabled: false
    assert_no_text "Unhide amounts to change split amounts."
    assert_equal %w[30.00 20.00 5.00], draft_amounts
    settled_click_button "Auto-Distribute"
    assert_text "Split amounts distributed."
    assert_equal %w[30.00 24.00 6.00], draft_amounts
    assert_equal before, ledger
    assert_field "split_rows_0_memo", with: "Keep this draft memo"
    capture("shown-distribute")
  end

  test "Update Total cannot change a hidden mismatch; amounts and the action return on Unhide" do
    before = ledger
    settled_click_button "Save split"
    assert_selector ".split-editor__mismatch dd", text: "-$5.00"
    assert_equal before, ledger
    hide_amounts
    assert_selector ".split-editor__mismatch dd", exact_text: "•••••", count: 3
    assert_selector ".split-editor__mismatch dt", text: "Remainder"
    capture("hidden-mismatch")
    assert_button "Update Total", disabled: true
    assert_text "Unhide amounts to change split amounts."
    assert_button "Adjust Manually", disabled: false
    assert_equal %w[30.00 20.00 5.00], draft_amounts
    assert_equal before, ledger

    unhide_amounts
    assert_selector ".split-editor__mismatch dd", text: "-$5.00"
    assert_button "Update Total", disabled: false
    settled_click_button "Update Total"
    assert_text "Nothing is saved until you press Save."
    assert_equal %w[25.00 20.00 5.00], draft_amounts
    assert_equal before, ledger
    capture("shown-mismatch")
  end

  private
    def open_plan_menu
      settled_click_button_until("plan-menu-trigger") { page.has_selector?("#plan-menu:not([hidden])", wait: 0) }
    end

    def hide_amounts
      open_plan_menu
      within("#plan-menu") do
        settled_click_button_until("Hide Amounts") { page.document.has_selector?("#hide-amounts-dialog[open]", wait: 0) }
      end
      within("#hide-amounts-dialog") do
        settled_click_button_until("Continue") { page.document.has_no_selector?("#hide-amounts-dialog[open]", visible: :all, wait: 0) }
      end
      assert_selector "html[data-amounts-masked]", visible: :all
    end

    def unhide_amounts
      open_plan_menu
      within("#plan-menu") do
        settled_click_button_until("Unhide Amounts") { page.document.has_no_selector?("html[data-hide-amounts]", wait: 0) }
      end
      assert_no_selector "#split_outflow[readonly]"
    end

    def draft_amounts
      %w[split_outflow split_rows_0_outflow split_rows_1_outflow].map { |id| find_field(id).value }
    end

    def ledger
      [ @account.reload.balance, @transaction.reload.amount, @transaction.sub_transactions.not_deleted.order(:id).pluck(:id, :amount),
        @plan.reload.server_knowledge, UndoStep.where(budget: @plan).count ]
    end

    def capture(name)
      return unless ENV["SPLIT_PRIVACY_PROOF"]

      find(".split-editor .plan-settings__actions", match: :first).execute_script("this.scrollIntoView({ block: 'end' })")
      save_screenshot(File.join(ENV.fetch("SPLIT_PRIVACY_PROOF"), "#{name}.png"))
    end
end
