require "test_helper"

class PlanMonthPreviewTest < ActionDispatch::IntegrationTest
  test "next-month preview applies the observed carry and Ready to Assign examples without writes" do
    travel_to Date.new(2026, 12, 14) do
      user = users(:one)
      sign_in_as(user)
      plan = PlanLifecycle.create_plan(user, name: "Future preview")
      cash = Account.open!(budget: plan, attributes: { "name" => "Synthetic Checking", "type" => "checking", "balance" => 1_000_000 })
      visa = plan.accounts.create!(name: "Synthetic Visa", type: "creditCard")
      group = plan.category_groups.create!(name: "Test categories")
      groceries, dining, entertainment, vacation, transportation = %w[Groceries Dining Entertainment Vacation Transportation].map { |name| group.categories.create!(name: name, budget: plan) }
      december = Date.current.beginning_of_month
      january = december.next_month
      writer = TransactionWriter.new(plan)
      spend = ->(account, category, amount) do
        Transaction.transaction do
          writer.persist_new!(writer.build({ "account_id" => account.public_id, "category_id" => category.public_id, "amount" => amount, "date" => Date.current.iso8601, "cleared" => "cleared", "approved" => true }))
        end
      end
      groceries.month_categories.create!(month: december, budgeted: 50_000)
      spend.call(cash, groceries, -80_000)
      preview = users_budget_path(plan.public_id, month: "2027-01")
      get preview
      assert_response :success
      assert_select "h2", text: "January 2027 preview"
      assert_select ".shell-panel-row dd button[data-testid=ready-breakdown-trigger]", text: "Ready to Assign $920.00"
      assert_amounts groceries, "$0.00", "$0.00", "$0.00"

      spend.call(visa, dining, -60_000)
      get preview
      assert_select ".shell-panel-row dd button[data-testid=ready-breakdown-trigger]", text: "Ready to Assign $920.00"
      assert_amounts dining, "$0.00", "$0.00", "$0.00"
      assert_amounts visa.payment_category, "$0.00", "$0.00", "$0.00"

      # Normalize the additional $10 cash shortfall to a separate synthetic
      # transaction while preserving the captured $170 assigned / $40 shortfall.
      entertainment.month_categories.create!(month: december, budgeted: 20_000)
      vacation.month_categories.create!(month: december, budgeted: 100_000)
      spend.call(cash, entertainment, -30_000)
      get preview
      assert_select ".shell-panel-row dd button[data-testid=ready-breakdown-trigger]", text: "Ready to Assign $790.00"
      assert_amounts vacation, "$0.00", "$0.00", "$100.00"
      transportation.month_categories.create!(month: january, budgeted: 40_000)
      assert_no_changes -> { [ plan.reload.attributes, UndoStep.count, MonthCategory.order(:id).map(&:attributes), Transaction.count, PlanMonthNote.count ] } do
        get preview
      end
      assert_response :success
      assert_amounts transportation, "$40.00", "$0.00", "$40.00"
      assert_select ".shell-panel-row dd button[data-testid=ready-breakdown-trigger]", text: "Ready to Assign $750.00"
      # #409: next month has Assigned editors and the Undo and Redo buttons, but no note form.
      assert_select "main form:not(.budget-grid__assigned), [data-month-note-form]", count: 0
      assert_select "[data-controller~='undo-shortcuts']", count: 1
      assert_select "a[aria-label='Previous month'][href=?]", users_budget_path(plan.public_id)
      assert_select "button[aria-label='Next month'][disabled]"
      assert_select "a[href=?]", users_budget_path(plan.public_id), text: "Today"

      # These layers deliberately keep their existing future-month contracts.
      patch users_budget_month_note_path(plan.public_id, "2027-01"), params: { note: { body: "Future" } }
      assert_response :not_found
      token = user.sessions.create!(ip_address: "127.0.0.1", user_agent: "test").generate_api_token!
      get "/v1/plans/#{plan.public_id}/months/2027-01-01", headers: { "Authorization" => "Bearer #{token}" }
      assert_response :bad_request
      assert_equal 0, plan.plan_month_notes.count

      other = PlanLifecycle.create_plan(users(:two), name: "Unowned")
      get users_budget_path(other.public_id, month: "2027-01")
      assert_response :not_found
    end
  end

  private
    def assert_amounts(category, assigned, activity, available)
      assert_select "tr[data-snapshot-category=?]", category.public_id do
        assert_select "td[data-label=Assigned] .money", text: assigned
        assert_select "td[data-label=Activity]", text: activity
        assert_select "td[data-label=Available]", text: available
      end
    end
end
