module Users
  # #56 CAT-01 (create half) [reference]: the plan toolbar's Add Category
  # Group opens a small popup; OK places the empty group at the top of the
  # plan and Cancel writes nothing. The failure messages are the reference's:
  # an empty name reads "The group name is required." and an existing name
  # reads "This group name already exists", with the popup kept open.
  class CategoryGroupsController < ApplicationController
    before_action :set_budget

    def create
      name = params.dig(:category_group, :name).to_s.strip
      error = if name.empty?
        "The group name is required."
      elsif @budget.category_groups.not_deleted.where(name: name).exists?
        "This group name already exists"
      end

      if error
        redirect_to users_budget_path(@budget.public_id, add_group: 1), flash: {
          category_group_error: error, category_group_name: params.dig(:category_group, :name).to_s }
      else
        @budget.category_groups.create!(name: name, position: (@budget.category_groups.minimum(:position) || 1) - 1)
        redirect_to users_budget_path(@budget.public_id), notice: "Category group added."
      end
    end

    private
      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end
  end
end
