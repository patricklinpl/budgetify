require "test_helper"

# #417 payee renaming rules in the payee manager, their Undo steps and Combine.
# [reference] fixtures/undocumented/payees/renaming_rule/ and combine/. The Undo
# of a rule edit is [unverified] in YNAB; the rest is [engineering]. Synthetic data.
class PayeeRenameRulesTest < ActionDispatch::IntegrationTest
  def turbo = { "X-Turbo-Request-Id" => "rules" }

  setup do
    @user = User.create!(email_address: "rules@example.com", password: "password123")
    sign_in_as(@user)
    @budget = PlanLifecycle.create_plan(@user, name: "Rules plan")
    @store = @budget.payees.create!(name: "AUD Store")
    @shop = @budget.payees.create!(name: "AUD Shop")
  end

  def rules_path(payee) = users_budget_payee_rename_rules_path(@budget.public_id, payee.public_id)
  def rule_path(payee, rule) = users_budget_payee_rename_rule_path(@budget.public_id, payee.public_id, rule.id)
  def add(payee, operator, text) = post(rules_path(payee), params: { rename_rule: { operator: operator, text: text } }, headers: turbo)
  def undo_step = post(users_budget_undo_path(@budget.public_id), headers: turbo)
  def redo_step = post(users_budget_redo_path(@budget.public_id), headers: turbo)
  def rule_rows = PayeeRenameRule.order(:id).pluck(:payee_id, :operator, :text)

  test "[reference] a rule is saved when it is added, listed with Remove renaming rule, and the text is shown" do
    add(@store, "contains", " AUD Import Store ")
    assert_equal [ [ @store.id, "contains", "AUD Import Store" ] ], rule_rows
    get users_budget_payees_path(@budget.public_id)
    assert_select "p", text: "Imported payees that match these rules will be renamed."
    assert_select "#payee-#{@store.public_id} .payee-rules__text", text: "AUD Import Store"
    assert_select "#payee-#{@store.public_id} button", text: "Remove renaming rule"
    assert_select "#payee-#{@store.public_id} select option[selected]", text: "Contains"
  end

  test "[engineering] a blank or duplicate rule is rejected inline and writes nothing" do
    add(@store, "contains", "  ")
    follow_redirect!
    assert_select "#payee-#{@store.public_id} .field__error", text: "Text cannot be blank."
    add(@store, "contains", "x")
    follow_redirect!
    add(@store, "contains", "X")
    follow_redirect!
    assert_select "#payee-#{@store.public_id} .field__error", text: "This renaming rule already exists."
    assert_equal 1, PayeeRenameRule.count
    assert_equal 1, UndoStep.where(kind: "payee_rule").count
  end

  test "[engineering] adding a rule is one Undo step: Undo removes it and Redo adds it again" do
    add(@store, "contains", "aud import")
    id = PayeeRenameRule.first.id
    undo_step
    assert_equal [], rule_rows
    redo_step
    assert_equal [ [ id, @store.id, "contains", "aud import" ] ], PayeeRenameRule.pluck(:id, :payee_id, :operator, :text)
  end

  test "[reference] changing Contains to Is saves at once; Undo restores the old operator and text" do
    add(@store, "contains", "aud import")
    rule = PayeeRenameRule.first
    patch rule_path(@store, rule), params: { rename_rule: { operator: "is" } }, headers: turbo
    assert_equal [ [ @store.id, "is", "aud import" ] ], rule_rows
    undo_step
    assert_equal [ [ @store.id, "contains", "aud import" ] ], rule_rows
    redo_step
    assert_equal [ [ @store.id, "is", "aud import" ] ], rule_rows
  end

  test "[reference] removing a rule needs no confirmation; Undo recreates it and Redo removes it" do
    add(@store, "is", "aud import")
    rule = PayeeRenameRule.first
    delete rule_path(@store, rule), headers: turbo
    assert_equal [], rule_rows
    undo_step
    assert_equal [ [ rule.id, @store.id, "is", "aud import" ] ], PayeeRenameRule.pluck(:id, :payee_id, :operator, :text)
    redo_step
    assert_equal [], rule_rows
  end

  test "[engineering] Undo refuses, changing nothing, when the rule changed after the step" do
    add(@store, "contains", "aud import")
    PayeeRenameRule.first.update!(text: "edited elsewhere")
    undo_step
    follow_redirect!
    assert_select ".shell-undo-status", text: UndoPayeeRule::STALE
    assert_equal [ [ @store.id, "contains", "edited elsewhere" ] ], rule_rows
  end

  test "[engineering] a rule of another plan or of a transfer payee cannot be reached" do
    other = PlanLifecycle.create_plan(@user, name: "Other plan")
    foreign = other.payees.create!(name: "Foreign").rename_rules.create!(operator: "is", text: "x")
    patch users_budget_payee_rename_rule_path(@budget.public_id, @store.public_id, foreign.id), params: { rename_rule: { operator: "is" } }, headers: turbo
    assert_response :not_found
    assert_equal "is", foreign.reload.operator
  end

  test "[engineering] Combine moves the rules, drops a duplicate, and Undo and Redo restore them exactly" do
    @store.rename_rules.create!(operator: "contains", text: "store")
    @shop.rename_rules.create!(operator: "contains", text: "STORE")
    own = @shop.rename_rules.create!(operator: "is", text: "shop")
    original = PayeeRenameRule.order(:id).pluck(:id, :payee_id, :operator, :text)
    post combine_users_budget_payees_path(@budget.public_id), params: { payee_ids: [ @store.public_id, @shop.public_id ], name: "AUD Store" }, headers: turbo
    kept = @budget.payees.not_deleted.find_by!(name: "AUD Store")
    combined = PayeeRenameRule.order(:id).pluck(:id, :payee_id, :operator, :text)
    assert_equal [ [ original[0][0], kept.id, "contains", "store" ], [ own.id, kept.id, "is", "shop" ] ], combined
    undo_step
    assert_equal original, PayeeRenameRule.order(:id).pluck(:id, :payee_id, :operator, :text)
    redo_step
    assert_equal combined, PayeeRenameRule.order(:id).pluck(:id, :payee_id, :operator, :text)
    undo_step
    assert_equal original, PayeeRenameRule.order(:id).pluck(:id, :payee_id, :operator, :text)
  end

  test "[engineering] Undo of a combine refuses when a moved rule was edited after it" do
    @shop.rename_rules.create!(operator: "is", text: "shop")
    post combine_users_budget_payees_path(@budget.public_id), params: { payee_ids: [ @store.public_id, @shop.public_id ], name: "AUD Store" }, headers: turbo
    PayeeRenameRule.first.destroy!
    undo_step
    follow_redirect!
    assert_select ".shell-undo-status", text: UndoHistory::STALE
  end
end
