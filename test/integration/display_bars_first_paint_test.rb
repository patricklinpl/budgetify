require "test_helper"

# DISPLAY-BARS-01: the remembered Progress Bars state is applied by a tiny inline
# script in the shell head, ahead of the stylesheet, so a reload with bars Off does
# not flash the bars before the Stimulus controller connects. [engineering]
class DisplayBarsFirstPaintTest < ActionDispatch::IntegrationTest
  test "the shell head applies the remembered bars state before the stylesheet" do
    user = User.create!(email_address: "bars-paint@example.com", password: "password123")
    sign_in_as(user)
    budget = PlanLifecycle.create_plan(user, name: "Paint plan")
    get users_budget_path(budget.public_id)
    html = response.body
    script = html.index('getItem("budgetify.tableBars")')
    sheet = html.index('rel="stylesheet"')
    assert script, "inline bars script missing"
    assert sheet
    assert_operator script, :<, sheet
    assert_match(/setAttribute\("data-table-bars"/, html)
  end
end
