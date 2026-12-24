require "application_system_test_case"

# #55 ACCT-03 engineering policy. Only note persistence is reference-tested.
class AccountMetadataSystemTest < ApplicationSystemTestCase
  setup do
    user = users(:one)
    @plan = PlanLifecycle.create_plan(user, name: "Account edits")
    @account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 1_000_000 })
    @path = edit_users_budget_account_path(@plan.public_id, @account.public_id)
    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit @path
  end

  test "a stale rename cannot erase a newer note and a fresh retry keeps it" do
    conflict("Account nickname", "Everyday", "Note", "Updated")
    click_link "Open the current version"
    assert_field "Note", with: "Updated"
    fill_in "Account nickname", with: "Everyday"
    click_button "Save account"
    assert_text "Account saved."
    visit @path
    page.refresh
    assert_field "Account nickname", with: "Everyday"
    assert_field "Note", with: "Updated"
  end

  test "a stale note cannot undo a rename" do
    conflict("Note", "Draft", "Account nickname", "Everyday")
    click_link "Cancel"
    assert_no_current_path @path
    visit @path
    assert_field "Account nickname", with: "Everyday"
    assert_field "Note", with: ""
  end

  test "competing notes require an informed second save" do
    conflict("Note", "My draft", "Note", "Their note")
    click_button "Save account"
    assert_text "Account saved."
    assert_equal "My draft", @account.reload.note
  end

  private
    def conflict(field, draft, other_field, current)
      fill_in field, with: draft
      other = open_new_window
      within_window other do
        visit @path
        fill_in other_field, with: current
        click_button "Save account"
        assert_text "Account saved."
      end
      other.close
      snapshot = @account.reload.attributes
      knowledge = @plan.reload.server_knowledge
      click_button "Save account"
      assert_selector "[role=alert]", text: "Another edit changed this account"
      assert_selector "[role=alert]", text: current
      assert_field field, with: draft
      assert_equal snapshot, @account.reload.attributes
      assert_equal knowledge, @plan.reload.server_knowledge
    end
end
