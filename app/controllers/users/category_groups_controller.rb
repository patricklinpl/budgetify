module Users
  # #56 CAT-01 (create half) [reference]: the plan toolbar's Add Category
  # Group opens a small popup; OK places the empty group at the top of the
  # plan and Cancel writes nothing. The failure messages are the reference's:
  # an empty name reads "The group name is required." and an existing name
  # reads "This group name already exists", with the popup kept open.
  class CategoryGroupsController < ApplicationController
    layout "app_shell"

    before_action :set_budget
    before_action :set_group, except: :create

    def create
      name = params.dig(:category_group, :name).to_s.strip
      error = if name.empty?
        "The group name is required."
      elsif NameCheck.taken?(@budget.category_groups, name)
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

    # CAT-05 [reference]: renaming or hiding a group preserves its categories
    # and amounts. The edit page reuses the create-form messages [engineering];
    # the reference capture did not test group rename validation.
    def edit
      load_form
    end

    def update
      @name = params.dig(:category_group, :name).to_s.strip
      visibility = params.dig(:category_group, :hidden)
      @hidden = visibility == "true"
      @errors = []
      if NameCheck.key(@name).empty?
        @errors << "The group name is required."
      elsif @name.length > CategoryGroup::MAX_NAME_LENGTH
        @errors << "Enter a group name of up to #{CategoryGroup::MAX_NAME_LENGTH} characters."
      elsif NameCheck.key(@name) == NameCheck.key(Budget::CREDIT_CARD_PAYMENTS_GROUP_NAME) || NameCheck.taken?(@budget.category_groups, @name, record: @group)
        @errors << "This group name already exists"
      end
      @errors << "Choose whether the group is hidden." unless %w[true false].include?(visibility)
      if @errors.any?
        load_empty
        return render :edit, status: :unprocessable_entity
      end

      @group.update!(name: @name, hidden: @hidden)
      redirect_to users_budget_path(@budget.public_id), notice: "Category group saved."
    end

    # CAT-05 [reference]: an empty group deletes directly. A populated group
    # requires the separate CAT-06 flow, even if its categories have no money.
    def destroy
      if params[:return_assigned] == "1"
        CategoryRemoval.return_group_assignment!(@group, digest: params[:return_digest], user: Current.user)
        return redirect_to users_budget_path(@budget.public_id), notice: "Category group deleted. Assigned money returned to Ready to Assign."
      end

      @group.with_lock do
        unless @group.categories.not_deleted.exists?
          CategoryRemoval.delete_group!(@group)
          return redirect_to users_budget_path(@budget.public_id), notice: "Category group deleted."
        end
      end
      load_form
      @errors << "Only an empty category group can be deleted without confirmation."
      render :edit, status: :unprocessable_entity
    rescue CategoryRemoval::Blocked => error
      load_form
      @errors << error.message
      render :edit, status: :unprocessable_entity
    end

    private
      def set_group
        @group = @budget.category_groups.editable_in_plan.find_by!(public_id: params[:public_id])
      end

      def load_form
        @name = @group.name
        @hidden = @group.hidden
        @errors = []
        load_empty
      end

      def load_empty
        @empty = !@group.categories.not_deleted.exists?
        @assignment_return = CategoryRemoval.group_assignment_return(@group) unless @empty
      end
      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end
  end
end
