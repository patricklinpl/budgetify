require "application_system_test_case"

# #66 LOAN-08 item 6: the sidebar CLOSED section keeps its collapse across a
# reload [reference, captured 2026-12-02]. Stored per browser [engineering].
class ClosedSectionPersistSystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    @plan = @user.budgets.create!(name: "Household")
    old = Account.open!(budget: @plan, attributes: { "name" => "Old Card", "type" => "otherAsset", "balance" => 0 })
    old.update!(closed: true)
  end

  test "collapsing CLOSED survives a reload and opening it again survives too" do
    visit users_budget_path(@plan.public_id)
    assert_selector "details.app-shell-account-group--closed[open]"
    find("details.app-shell-account-group--closed > summary").click
    assert_no_selector "details.app-shell-account-group--closed[open]"

    visit users_budget_path(@plan.public_id)
    assert_selector "details.app-shell-account-group--closed", visible: :all
    assert_no_selector "details.app-shell-account-group--closed[open]"

    find("details.app-shell-account-group--closed > summary").click
    assert_selector "details.app-shell-account-group--closed[open]"
    visit users_budget_path(@plan.public_id)
    assert_selector "details.app-shell-account-group--closed[open]"
  end
end
