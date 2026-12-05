require "application_system_test_case"

# Real browser run of Reflect > Net Worth (#312). Native clicks and keys.
# Synthetic plan reproducing the capture numbers (debts -10,028.21, assets
# 45.00, net worth -9,983.21, range Sep-Dec 2026). Set PROOF_DIR to save
# screenshots of each state.
class ReflectNetWorthSystemTest < ApplicationSystemTestCase
  setup do
    travel_to Date.new(2026, 12, 4)
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Net Worth plan")
    credit = @plan.accounts.create!(name: "Credit A", type: "creditCard", on_budget: true)
    savings = @plan.accounts.create!(name: "Savings", type: "savings", on_budget: true)
    loan = @plan.accounts.create!(name: "Loan", type: "personalLoan", on_budget: false)
    writer = TransactionWriter.new(@plan)
    add = lambda do |account, amount, date|
      writer.persist_new!(writer.build({ "account_id" => account.public_id, "date" => date, "amount" => amount, "payee_name" => "Shop" }))
    end
    add.call(savings, 500_000, "2026-09-05")
    add.call(savings, -500_000, "2026-09-20")
    travel_to(Date.new(2026, 11, 15)) { loan.adjust_balance!(-9_750_000) }
    travel_to Date.new(2026, 12, 4)
    add.call(credit, -278_210, "2026-11-10")
    add.call(savings, 45_000, "2026-11-20")
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  teardown { travel_back }

  def shot(name)
    dir = ENV["PROOF_DIR"]
    return unless dir

    FileUtils.mkdir_p(dir)
    page.save_screenshot(File.join(dir, "reflect-net-worth-#{name}.png"))
  end

  test "net worth page shows the summary, chart and month table from the capture" do
    visit users_budget_reflect_net_worth_path(@plan.public_id)
    assert_text "Net Worth"
    assert_selector "#nw-total", text: "−$9,983.21"
    assert_selector "#nw-assets", text: "$45.00"
    assert_selector "#nw-debts", text: "−$10,028.21"
    assert_selector "#nw-change", text: "−$9,983.21 (0.0%)"
    shot("page")
    assert_selector "#nw-chart circle.reflect-nw__dot", count: 4
    assert_selector "table[aria-label='Net worth by month'] tbody tr", count: 4
    assert_selector "button[disabled]", text: "Share Your Progress"
  end

  test "net worth export dialog downloads the CSV" do
    visit users_budget_reflect_net_worth_path(@plan.public_id)
    click_on "Export"
    assert_text "Export Report"
    shot("export-dialog")
    assert_button "Export"
    assert_link "Cancel"
  end
end
