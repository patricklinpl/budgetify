require "test_helper"
require "zip"

# #64: the captured report grids follow plan order. Exercise real saved group
# and sibling reorders after recording spending, not insertion order fixtures.
class ReflectPlanOrderTest < ActionDispatch::IntegrationTest
  setup do
    travel_to Time.zone.local(2026, 12, 22, 12)
    user = users(:one)
    sign_in_as(user)
    @plan = PlanLifecycle.create_plan(user, name: "Synthetic report order")
    account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 1_000_000 })
    first = @plan.category_groups.create!(name: "First created")
    second = @plan.category_groups.create!(name: "Second created")
    first_sibling = second.categories.create!(budget: @plan, name: "First sibling")
    second_sibling = second.categories.create!(budget: @plan, name: "Second sibling")
    other = first.categories.create!(budget: @plan, name: "Other sibling")
    writer = TransactionWriter.new(@plan)
    { first_sibling => -10_000, second_sibling => -20_000, other => -30_000, nil => -7_000 }.each do |category, amount|
      writer.persist_new!(writer.build("account_id" => account.public_id, "date" => "2026-12-02", "amount" => amount,
        "category_id" => category&.public_id))
    end

    assert PlanOrder.move(@plan, kind: "group", source: second.public_id, before: first.public_id, direction: nil)
    assert PlanOrder.move(@plan, kind: "category", source: second_sibling.public_id, before: first_sibling.public_id, direction: nil)
    assert_equal [ second.id, first.id ], @plan.category_groups.where(id: [ first.id, second.id ]).order(:position, :id).ids
    assert_equal [ second_sibling.id, first_sibling.id ], second.categories.order(:position, :id).ids
    @knowledge = @plan.reload.server_knowledge
  end

  test "Income v Expense reads saved order in the table without changing totals" do
    get users_budget_reflect_income_expense_path(@plan.public_id)
    assert_response :ok
    assert_select "#ive-total-expenses td", "−$67.00"
    assert_equal [ "Second created", "Uncategorized", "First created" ], css_select("details.reflect-ive__group summary").map { |node| node.text.strip }
    assert_equal [ "Second sibling", "First sibling" ], css_select("table[aria-label='Second created by month'] tbody tr:not(.reflect-ive__total) td[data-label=Category]").map(&:text)
    assert_equal @knowledge, @plan.reload.server_knowledge
  end

  test "Income v Expense CSV keeps the plan order and totals" do
    post users_budget_reflect_income_expense_export_path(@plan.public_id)
    assert_response :ok
    csv = response.body.split("\r\n")
    assert_equal [
      '"Second created",0.00,0.00,-30.00,-10.00,-30.00',
      '"Second sibling",0.00,0.00,-20.00,-6.67,-20.00',
      '"First sibling",0.00,0.00,-10.00,-3.33,-10.00',
      '"Uncategorized",0.00,0.00,-7.00,-2.33,-7.00',
      '"Uncategorized",0.00,0.00,-7.00,-2.33,-7.00',
      '"First created",0.00,0.00,-30.00,-10.00,-30.00',
      '"Other sibling",0.00,0.00,-30.00,-10.00,-30.00'
    ], csv[3..9]
    assert_includes csv, '"Total Expenses",0.00,0.00,-67.00,-22.33,-67.00'
    assert_equal @knowledge, @plan.reload.server_knowledge
  end

  test "Spending Trends grid CSV reads the saved sibling order and keeps the Uncategorized slot" do
    post users_budget_reflect_trends_export_path(@plan.public_id)
    assert_response :ok
    grid = nil
    Zip::File.open_buffer(response.body.b) do |zip|
      grid = zip.read("budgetify-reflect-spending-trends-2026-12-22.csv")
    end
    assert_equal [
      '"Category Group","Category","Oct 2026","Nov 2026","Dec 2026","Average","Total"',
      '"Second created","Second sibling",0.00,0.00,-20.00,-6.67,-20.00',
      '"Second created","First sibling",0.00,0.00,-10.00,-3.33,-10.00',
      '"","Uncategorized",0.00,0.00,-7.00,-2.33,-7.00',
      '"First created","Other sibling",0.00,0.00,-30.00,-10.00,-30.00'
    ].join("\r\n"), grid
    assert_equal @knowledge, @plan.reload.server_knowledge
  end
end
