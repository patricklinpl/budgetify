module Users
  class PlanOrdersController < ApplicationController
    def update
      budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      moved = PlanOrder.move(budget, kind: params[:kind], source: params[:source], direction: params[:direction], before: params[:before])
      if moved
        redirect_to users_budget_path(budget.public_id, reorder_focus: params[:source], reorder_keyboard: ("1" if params[:keyboard] == "1")), status: :see_other, notice: "Plan order saved."
      else
        redirect_to users_budget_path(budget.public_id), status: :see_other, alert: "The plan order did not change."
      end
    end
  end
end
