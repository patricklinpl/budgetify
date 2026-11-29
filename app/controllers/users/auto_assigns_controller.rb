module Users
  # Whole-plan Auto-Assign (Underfunded, Reset Available Amounts, Reset Assigned
  # Amounts) for the current month. GET shows the preview and writes nothing;
  # POST applies exactly the previewed lines as one Undo step, or changes nothing
  # and says why. Scoped to the current user's plan.
  class AutoAssignsController < ApplicationController
    layout "app_shell"

    before_action :set_budget

    def show
      @plan = AutoAssign.build(@budget, params[:kind].to_s)
    rescue AutoAssign::Refused => e
      redirect_to users_budget_path(@budget.public_id), alert: e.message
    end

    def create
      kind = params[:kind].to_s
      plan = AutoAssign.apply!(budget: @budget, kind: kind, user: Current.user, expected_digest: params[:digest], history: undo_history)
      announce_undo_notice
      keep_undo_history_for(users_budget_path(@budget.public_id))
      fmt = @budget.currency_format
      notice = if kind == "underfunded"
        "Assigned #{fmt.format_milliunits(plan.lines.sum(&:delta))} across #{plan.lines.size} categories. Undo reverses it."
      else
        "Updated the assigned amount for #{plan.lines.size} categories. Undo reverses it."
      end
      redirect_to users_budget_path(@budget.public_id), notice: notice
    rescue AutoAssign::Refused => e
      redirect_to users_budget_path(@budget.public_id), alert: e.message
    end

    private
      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end
  end
end
