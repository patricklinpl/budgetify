require "application_system_test_case"

# Real browser run of Reflect > Age of Money (#312). Synthetic plan: one $1000
# inflow on Sep 1 and ten $10 outflows on Sep 27, so the page reads "26 days"
# like the capture. Set PROOF_DIR to save screenshots of each state.
class ReflectAgeOfMoneySystemTest < ApplicationSystemTestCase
  setup do
    travel_to Date.new(2026, 12, 4)
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Age of Money plan")
    @cash = @plan.accounts.create!(name: "Cash", type: "cash", on_budget: true)
    @writer = TransactionWriter.new(@plan)
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  teardown { travel_back }

  def add(amount, date)
    @writer.persist_new!(@writer.build({ "account_id" => @cash.public_id, "date" => date, "amount" => amount, "payee_name" => "Shop" }))
  end

  def shot(name)
    dir = ENV["PROOF_DIR"]
    return unless dir

    FileUtils.mkdir_p(dir)
    page.save_screenshot(File.join(dir, "reflect-age-of-money-#{name}.png"))
  end

  test "populated page shows the Current card and the area chart" do
    add(1_000_000, "2026-09-01")
    10.times { add(-10_000, "2026-09-27") }
    visit users_budget_reflect_age_of_money_path(@plan.public_id)
    assert_selector "#aom-days", text: "26 days"
    assert_selector "#aom-chart circle.reflect-aom__dot", count: 4
    assert_text "Understanding Age of Money"
    shot("populated")
  end

  # #64 REPORT-05 [reference T]: below the threshold the page asks for a
  # minimum of 10 transactions and shows no fabricated metric; the populated
  # formula stays U.
  test "empty state under the threshold" do
    add(1_000_000, "2026-09-01")
    6.times { add(-10_000, "2026-09-27") }
    visit users_budget_reflect_age_of_money_path(@plan.public_id)
    assert_text "Spend more money!"
    assert_text "minimum of 10 transactions"
    assert_no_selector "#aom-days"
    assert_no_selector ".reflect-aom__current"
    assert_no_selector "#aom-chart"
    shot("empty")
  end
end
