# The month pages (`?month=YYYY-MM`) of a plan: the figures of one month other
# than the current one, read from the plan's stored amounts. Used by the plan
# page and by the Assigned editor, which re-renders the next month's page when
# an amount is refused (#409).
module PlanSnapshot
  extend ActiveSupport::Concern

  private
    def load_snapshot_for(month)
      @current_plan_month = Date.current.beginning_of_month
      @first_plan_month = @budget.first_month
      @last_plan_navigation_month = @current_plan_month.next_month
      @snapshot_month = month
      @snapshot_preview = month > @current_plan_month
      @snapshot_groups = PlanGrid.build(@budget, month: month).first
      @stored_category_ids = MonthCategory.where(
        category_id: @budget.categories.select(:id), month: month
      ).pluck(:category_id).to_set
      @snapshot_summary = %i[assigned activity available].index_with { |key| @snapshot_groups.sum { |group| group.fetch(key) } }
      @snapshot_ready = ReadyToAssign.for(@budget, month)
    end
end
