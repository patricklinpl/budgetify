module Users
  class CategoryGroupMovesController < ApplicationController
    layout "app_shell"

    before_action :set_budget

    def new
      @category = PlanCategoryMove.categories(@budget).find_by!(public_id: params[:category_public_id])
      @groups = PlanCategoryMove.groups(@budget).where.not(id: @category.category_group_id)
    end

    def update
      category = PlanCategoryMove.move!(@budget, source: params[:category_public_id], source_group: params[:source_group],
        destination: params[:destination], placement: params[:placement], history: undo_history)
      keyboard = params[:keyboard] == "1" ? "1" : nil
      path = users_budget_path(@budget.public_id, reorder_focus: category.public_id, reorder_keyboard: keyboard, reorder_move_link: keyboard)
      keep_undo_history_for(path)
      redirect_to path, status: :see_other, notice: "Moved #{category.name} to #{category.category_group.name}."
    rescue PlanCategoryMove::Invalid => error
      path = users_budget_path(@budget.public_id)
      keep_undo_history_for(path)
      redirect_to path, status: :see_other, alert: error.message
    end

    private
      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end
  end
end
