module Users
  # #59 VIEW-01 (slice 1): create a saved view from the plan page. Plan-scoped:
  # an unknown plan id is a 404, and category ids from another plan are refused
  # with nothing written. Rename, change categories and delete are update and destroy (#59 S3).
  class SavedViewsController < ApplicationController
    before_action :set_budget

    def create
      view = SavedView.create_for(@budget, name: params.dig(:saved_view, :name), category_public_ids: params.dig(:saved_view, :category_ids))
      if view.persisted?
        redirect_to users_budget_path(@budget.public_id, view: view.public_id), notice: "View \"#{view.name}\" saved."
      else
        redirect_to users_budget_path(@budget.public_id, return_params), alert: view.errors.full_messages.to_sentence
      end
    end

    # Rename and reselect categories together (VIEW-02). Nothing else is touched.
    def update
      view = @budget.saved_views.find_by!(public_id: params[:id])
      view.update_for(name: params.dig(:saved_view, :name), category_public_ids: params.dig(:saved_view, :category_ids))
      if view.errors.empty?
        redirect_to users_budget_path(@budget.public_id, view: view.public_id), notice: "View \"#{view.name}\" updated."
      else
        redirect_to users_budget_path(@budget.public_id, return_params), alert: view.errors.full_messages.to_sentence
      end
    end

    # Moves a Manage Views row one place up or down (VIEW-05). The order is saved
    # for the plan and Manage Views opens again on arrival.
    def move
      SavedView.move(@budget, key: params[:key], direction: params[:direction])
      redirect_to users_budget_path(@budget.public_id, { manage_views: 1, view: (return_params[:view]) }.compact)
    end

    # Deletes the view and its category links only (VIEW-03). Never a category, a
    # group or an amount.
    def destroy
      view = @budget.saved_views.find_by!(public_id: params[:id])
      view.destroy!
      # [reference] YNAB keeps Manage Views open after a delete.
      redirect_to users_budget_path(@budget.public_id, manage_views: 1), notice: "View \"#{view.name}\" deleted."
    end

    private
      # A failed save goes back to the view that was open, so the grid does not
      # silently widen to every category. Only a view of this plan is honoured.
      def return_params
        id = params[:return_view].to_s
        id.present? && @budget.saved_views.exists?(public_id: id) ? { view: id } : {}
      end

      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end
  end
end
