require "application_system_test_case"

# #414: recorded vectors in the posted split editor, before any save.
class SplitAutoDistributeTest < ApplicationSystemTestCase
  setup do
    user = users(:one)
    @plan = PlanLifecycle.create_plan(user, name: "Auto-Distribute example")
    @account = Account.open!(budget: @plan, attributes: { "name" => "Checking", "type" => "checking", "balance" => 100_000 })
    group = @plan.category_groups.create!(name: "Everyday")
    @groceries = group.categories.create!(budget: @plan, name: "Weekly Pantry")
    @dining = group.categories.create!(budget: @plan, name: "Evening Meals")
    writer = TransactionWriter.new(@plan)
    @transaction = writer.persist_new!(writer.build("date" => Date.current.iso8601, "amount" => -30_000, "account_id" => @account.public_id,
      "category_id" => @groceries.public_id))
    visit users_sign_in_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_button "Log in"
    assert_no_current_path users_sign_in_path
  end

  test "the recorded 20 and 5 preview to 24 and 6 without writing, then Save writes those amounts once" do
    open_editor
    select "Weekly Pantry", from: "split_rows_0_category_id"
    select "Evening Meals", from: "split_rows_1_category_id"
    fill_in "split_rows_0_memo", with: "Keep this memo"
    fill_in "split_rows_0_outflow", with: "20"
    fill_in "split_rows_1_outflow", with: "5"
    capture("before")
    page.execute_script("window.splitPreviewDocument = true")
    click_button "Auto-Distribute"
    assert_text "Nothing is saved until you press Save split."
    assert page.evaluate_script("window.splitPreviewDocument")
    assert_equal [ [ "24.00", "" ], [ "6.00", "" ] ], row_values(2)
    assert_field "split_rows_0_memo", with: "Keep this memo"
    assert_not_saved
    assert_no_selector ".field__status", text: "Saving"
    capture("preview")

    find_field("split_rows_0_outflow").send_keys :escape
    assert_field "split_rows_0_outflow", with: "24.00"
    click_button "Save split"
    assert_text "Split saved."
    assert_equal(-30_000, @transaction.reload.amount)
    assert_equal 70_000, @account.reload.balance
    assert_equal [ [ -24_000, @groceries.id, "Keep this memo" ], [ -6_000, @dining.id, "" ] ],
      @transaction.sub_transactions.not_deleted.order(:id).pluck(:amount, :category_id, :memo)
    assert_equal 1, UndoStep.where(budget: @plan).count
    visit editor_path
    assert_equal [ [ "24.00", "" ], [ "6.00", "" ] ], row_values(2)
    capture("saved")
  end

  test "the other recorded vectors keep blanks, distribute the rounding cent, and preserve a mixed sign" do
    vectors = [
      [ "30.00", [ [ "10", "" ], [ "", "" ] ], [ [ "30.00", "" ], [ "", "" ] ] ],
      [ "30.01", [ [ "10", "" ], [ "10", "" ], [ "10", "" ] ], [ [ "10.01", "" ], [ "10.00", "" ], [ "10.00", "" ] ] ],
      [ "30.02", [ [ "10.01", "" ], [ "10", "" ], [ "10", "" ] ], [ [ "10.02", "" ], [ "10.00", "" ], [ "10.00", "" ] ] ],
      [ "30.00", [ [ "40.01", "" ], [ "", "10" ] ], [ [ "40.00", "" ], [ "", "10.00" ] ] ]
    ]
    vectors.each do |total, rows, expected|
      open_editor
      click_button "Add row" if rows.length == 3
      fill_in "split_outflow", with: total
      set_rows(rows)
      click_button "Auto-Distribute"
      assert_text "Split amounts distributed."
      assert_equal expected, row_values(rows.length)
      assert_field "split_outflow", with: total
      assert_not_saved
    end
  end

  test "unverified net-zero and invalid inputs show a message and change nothing" do
    open_editor
    set_rows([ [ "10", "" ], [ "", "10" ] ])
    click_button "Auto-Distribute"
    assert_text "Split amounts must add up to a nonzero amount"
    assert_equal [ [ "10", "" ], [ "", "10" ] ], row_values(2)
    fill_in "split_rows_1_inflow", with: "10/3"
    click_button "Auto-Distribute"
    assert_text "Enter one valid outflow or inflow per split row"
    assert_equal [ [ "10", "" ], [ "", "10/3" ] ], row_values(2)
    assert_not_saved
  end

  test "a blank first line remains blank, and an inflow total keeps its direction" do
    @transaction = TransactionWriter.new(@plan).then do |writer|
      writer.persist_new!(writer.build("date" => Date.current.iso8601, "amount" => 30_010, "account_id" => @account.public_id))
    end
    open_editor
    click_button "Add row"
    set_rows([ [ "", "" ], [ "", "10" ], [ "", "10" ] ])
    click_button "Auto-Distribute"
    assert_text "Split amounts distributed."
    assert_equal [ [ "", "" ], [ "", "15.00" ], [ "", "15.01" ] ], row_values(3)
    assert_field "split_inflow", with: "30.01"
    assert_equal 30_010, @transaction.reload.amount
    assert_equal 100_010, @account.reload.balance
    assert_empty @transaction.sub_transactions.not_deleted
    assert_equal 0, UndoStep.where(budget: @plan).count
  end

  test "an opposite-direction net or an unrepresentable result leaves the editor untouched" do
    open_editor
    set_rows([ [ "", "20" ], [ "5", "" ] ])
    click_button "Auto-Distribute"
    assert_text "The total and split amounts must both be an outflow or both be an inflow"
    assert_equal [ [ "", "20" ], [ "5", "" ] ], row_values(2)

    open_editor
    set_rows([ [ "999999999.99", "" ], [ "", "999999999.98" ] ])
    click_button "Auto-Distribute"
    assert_text "These amounts cannot be distributed"
    assert_equal [ [ "999999999.99", "" ], [ "", "999999999.98" ] ], row_values(2)
    assert_not_saved
  end

  private
    def editor_path = edit_users_budget_account_transaction_split_path(@plan.public_id, @account.public_id, @transaction.public_id)

    def open_editor
      visit editor_path
      assert_selector "[data-controller~=field][data-field-ready=true]", minimum: 6
    end

    def set_rows(rows)
      rows.each_with_index do |(outflow, inflow), i|
        fill_in "split_rows_#{i}_outflow", with: outflow unless outflow.empty?
        fill_in "split_rows_#{i}_inflow", with: inflow unless inflow.empty?
      end
    end

    def row_values(count)
      count.times.map do |i|
        %w[outflow inflow].map { |kind| find_field("split_rows_#{i}_#{kind}").value }
      end
    end

    def assert_not_saved
      assert_current_path(Regexp.new("^#{Regexp.escape(editor_path.delete_suffix('/edit'))}(?:/edit)?$"))
      assert_equal(-30_000, @transaction.reload.amount)
      assert_equal 70_000, @account.reload.balance
      assert_empty @transaction.sub_transactions.not_deleted
      assert_equal 0, UndoStep.where(budget: @plan).count
    end

    def capture(name)
      return unless ENV["SPLIT_DISTRIBUTE_PROOF"].present?

      save_screenshot File.join(ENV.fetch("SPLIT_DISTRIBUTE_PROOF"), "split-distribute-#{name}.png")
    end
end
