module Users
  # #59 VIEW-01 (slice 1): create a saved view from the plan page. Plan-scoped:
  # an unknown plan id is a 404, and category ids from another plan are refused
  # with nothing written. Manage, rename and delete are later slices.
  class SavedViewsController < ApplicationController
    before_action :set_budget

    def create
      view = SavedView.create_for(@budget, name: params.dig(:saved_view, :name), category_public_ids: params.dig(:saved_view, :category_ids))
      if view.persisted?
        redirect_to users_budget_path(@budget.public_id, view: view.public_id), notice: "View \"#{view.name}\" saved."
      else
        redirect_to users_budget_path(@budget.public_id), alert: view.errors.full_messages.to_sentence
      end
    end

    private
      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end
  end
end
