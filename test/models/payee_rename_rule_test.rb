require "test_helper"

# Payee renaming rules (#417): validation, matching and precedence.
# [reference] fixtures/undocumented/payees/renaming_rule/. Synthetic data.
class PayeeRenameRuleTest < ActiveSupport::TestCase
  setup do
    @plan = PlanLifecycle.create_plan(users(:one), name: "Rules plan")
    @store = @plan.payees.create!(name: "AUD Store")
  end

  def rule!(payee, operator, text) = payee.rename_rules.create!(operator: operator, text: text)
  def match(text) = PayeeRenameRule::Matcher.new(@plan).payee_for(text)

  test "[engineering] text is stripped and a blank text is rejected with a message" do
    assert_equal "AUD Import", rule!(@store, "contains", "  AUD Import ").text
    blank = @store.rename_rules.build(operator: "is", text: "   ")
    assert_not blank.valid?
    assert_includes blank.errors.full_messages, "Text cannot be blank"
  end

  test "[engineering] an unknown operator is rejected" do
    assert_not @store.rename_rules.build(operator: "starts", text: "x").valid?
  end

  test "[engineering] the same operator and text, ignoring case, is a duplicate on one payee only" do
    rule!(@store, "contains", "Aud Import")
    dup = @store.rename_rules.build(operator: "contains", text: "AUD IMPORT ")
    assert_not dup.valid?
    assert_includes dup.errors.full_messages, "This renaming rule already exists"
    assert @store.rename_rules.build(operator: "is", text: "aud import").valid?
    assert @plan.payees.create!(name: "Other").rename_rules.build(operator: "contains", text: "aud import").valid?
  end

  test "[engineering] transfer and deleted payees cannot have rules" do
    account = @plan.accounts.create!(name: "Checking", type: "checking")
    transfer = @plan.payees.find_by!(transfer_account_id: account.id)
    assert_not transfer.rename_rules.build(operator: "is", text: "x").valid?
    @store.update!(deleted: true)
    assert_not @store.rename_rules.build(operator: "is", text: "x").valid?
  end

  test "[reference] contains matches inside the imported text and ignores case" do
    rule!(@store, "contains", "AUD Import Store")
    assert_equal @store, match("Aud Import Store")
    assert_equal @store, match("POS 12 aud import store NYC")
    assert_nil match("Another Store")
  end

  test "[engineering] is needs the whole text, ignoring case and outer spaces" do
    rule!(@store, "is", "aud import")
    assert_equal @store, match("  AUD Import ")
    assert_nil match("AUD Import Store")
  end

  test "[engineering] an is rule beats a contains rule, then the longest text, then the lowest id" do
    short = @plan.payees.create!(name: "Short")
    long = @plan.payees.create!(name: "Long")
    exact = @plan.payees.create!(name: "Exact")
    rule!(short, "contains", "aud")
    rule!(long, "contains", "aud import")
    assert_equal long, match("aud import store")
    rule!(exact, "is", "aud import store")
    assert_equal exact, match("AUD Import Store")
    first = @plan.payees.create!(name: "First")
    second = @plan.payees.create!(name: "Second")
    rule!(first, "contains", "zzz")
    rule!(second, "contains", "ZZZ")
    assert_equal first, match("zzz")
  end

  test "[engineering] rules of hidden payees apply and rules of deleted payees never do" do
    rule!(@store, "contains", "aud import")
    @store.update!(hidden: true)
    assert_equal @store, match("aud import")
    @store.update!(deleted: true)
    assert_nil match("aud import")
  end

  test "[engineering] rules of another plan never apply" do
    other = PlanLifecycle.create_plan(users(:one), name: "Other plan")
    rule!(other.payees.create!(name: "Elsewhere"), "contains", "aud import")
    assert_nil match("aud import")
  end
end
