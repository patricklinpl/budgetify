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

    # CAT-05, CAT-06 [reference]: an empty group deletes at once; assigned money
    # only needs a confirmation and returns to Ready to Assign; history needs a
    # replacement category (see CategoryRemoval).
    def destroy
      replacement = nil
      if params[:replacement_id].present?
        replacement = @budget.categories.find_by(public_id: params[:replacement_id])
        raise CategoryRemoval::Blocked, "Choose a replacement from the list." if replacement.nil?
      end
      result = CategoryRemoval.delete_group!(@group, replacement: replacement, return_assigned: params[:return_assigned] == "1",
        user: Current.user, digest: params[:impact_digest].to_s)
      notice = if replacement then "Category group deleted. Everything moved to #{replacement.name}."
      elsif result[:assigned_months].positive? then "Category group deleted. Assigned money returned to Ready to Assign."
      else "Category group deleted."
      end
      notice += " #{CategoryRemoval.views_notice(result[:removed_views])}" if result[:removed_views].any?
      redirect_to users_budget_path(@budget.public_id), notice: notice
    rescue CategoryRemoval::Blocked => error
      @selected = params[:replacement_id].to_s
      @removal_error = true
      load_form
      @errors << error.message unless @errors.include?(error.message)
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
        categories = @group.categories.not_deleted.to_a
        begin
          @impact = CategoryRemoval.impact(categories)
        rescue CategoryRemoval::Blocked => e
          (@errors ||= []) << e.message unless @errors&.include?(e.message)
          @impact = CategoryRemoval.impact(categories, check: false)
        end
        @digest = CategoryRemoval.digest(categories)
        @state = CategoryRemoval.state(@impact)
        @replacements = CategoryRemoval.replacements(@budget, categories.map(&:id))
      end

      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end
  end
end
