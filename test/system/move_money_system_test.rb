require "application_system_test_case"

# Real browser run of #408: a typed Assigned amount (submitted through Turbo),
# Move money and Cover Overspending each record an Undo step; Undo and Redo
# walk them, and a reload disables both. Synthetic data.
class MoveMoneySystemTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @plan = PlanLifecycle.create_plan(@user, name: "Move plan")
    @groceries = @plan.categories.find_by!(name: "Groceries")
    @dining = @plan.categories.find_by!(name: "Dining out")
    @month = Date.current.beginning_of_month
    account = @plan.accounts.create!(name: "Checking", type: "checking", balance: 1_000_000)
    @plan.transactions.create!(account: account, date: @month, amount: -10_000, category: @dining).apply_amounts!(1)
    visit users_sign_in_path
    fill_in "Email", with: @user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
    visit users_budget_path(@plan.public_id)
  end

  def assigned(category) = MonthCategory.find_by(category_id: category.id, month: @month)&.budgeted.to_i

  def assign(category, text)
    assert_selector "[data-controller~=field][data-field-ready=true]", minimum: 1, visible: :all
    find("[data-testid='assigned-editor-#{category.public_id}']").click
    field = find_field("Assigned for #{category.name}")
    field.set(text)
    field.send_keys(:enter)
  end

  test "the Available pill keeps its color and has no underline as a link in a narrow window" do
    assign(@groceries, "100")
    assert_text "Groceries assigned $100.00"
    [ 1400, 500 ].each do |width|
      page.current_window.resize_to(width, 900)
      link, inner = page.evaluate_script(<<~JS)
        (() => { const a = document.querySelector("a.budget-grid__move"), s = getComputedStyle(a);
          return [[s.textDecorationLine, s.color], getComputedStyle(a.closest("td")).color]; })()
      JS
      assert_equal [ "none", inner ], link, "at #{width} px"
    end
  ensure
    page.current_window.resize_to(*DESKTOP_WINDOW)
  end

  test "assign, move and cover, then Undo and Redo each, in the browser" do
    assign(@groceries, "100")
    assert_text "Groceries assigned $100.00"
    assert_button "Undo", disabled: false

    find("a.budget-grid__move[href='#{move_users_budget_category_path(@plan.public_id, @groceries.public_id)}']").click
    fill_in "Amount to move", with: "300"
    click_button "Move"
    assert_text "Amount to move"
    assert_text "Groceries has only $100.00 available"
    assert_equal [ 100_000, 0 ], [ assigned(@groceries), assigned(@dining) ]
    assert_field "Amount to move", with: "300"

    fill_in "Amount to move", with: "30"
    select("Dining out, -$10.00", from: "Move to (Available amount shown)")
    click_button "Move"
    assert_text "Moved $30.00 from Groceries to Dining out."
    assert_equal [ 70_000, 30_000 ], [ assigned(@groceries), assigned(@dining) ]
    assert_button "Undo", disabled: false

    assign(@dining, "1")
    assert_text "Dining out assigned $1.00"
    click_link "Cover"
    click_button "Cover $9.00"
    assert_text "overspending of $9.00 covered from"
    assert_equal 10_000, assigned(@dining)
    assert_equal 61_000, assigned(@groceries)

    4.times { click_button "Undo"; assert_text(/Undid /) }
    assert_equal [ 0, 0 ], [ assigned(@groceries), assigned(@dining) ]
    assert_button "Undo", disabled: true
    4.times { click_button "Redo"; assert_text(/Redid /) }
    assert_equal [ 61_000, 10_000 ], [ assigned(@groceries), assigned(@dining) ]

    visit users_budget_path(@plan.public_id)
    assert_button "Undo", disabled: true
    assert_button "Redo", disabled: true
  end
end
