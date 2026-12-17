module Users
  # Reorders groups and categories, and moves a category to another group
  # (#411). One PATCH each; the plan page's Move button and the edit pages'
  # "Group" and "Place after" selects both send it. PlanOrder does the work in
  # one write transaction. A refusal changes nothing and the redirect shows the
  # reason; the page then shows the order that is stored.
  #
  # `before` names the row the moved row goes in front of (blank: the end).
  # `after` (the edit pages) names the row it goes after, or "top:<group id>".
  class PlanOrdersController < ApplicationController
    layout "app_shell"

    before_action :set_budget

    def category
      category = @budget.categories.where(internal: false).find_by!(public_id: params[:public_id].to_s)
      group = params[:group].present? ? find_group(params[:group]) : category.category_group
      before = params.key?(:after) ? before_for(category, group) : find_row(params[:before])
      result = PlanOrder.move_category!(category, group: group, before: before, history: undo_history)
      announce_undo_notice
      keep_undo_history_for(users_budget_path(@budget.public_id))
      notice = if result[:moved] then "Moved #{category.name} to #{group.name}."
      elsif result[:changed] then "Moved #{category.name}."
      else "#{category.name} is already there."
      end
      redirect_to users_budget_path(@budget.public_id), notice: notice, flash: { move_focus: "category-#{category.public_id}" }
    rescue PlanOrder::Refused => e
      refused(e, edit_users_budget_category_path(@budget.public_id, params[:public_id]), "category-#{params[:public_id]}")
    end

    def group
      group = @budget.category_groups.where(internal: false).find_by!(public_id: params[:public_id].to_s)
      before = if params.key?(:after) then group_before_for(group)
      elsif params[:before].present? then @budget.category_groups.find_by!(public_id: params[:before].to_s)
      end
      result = PlanOrder.move_group!(group, before: before)
      keep_undo_history_for(users_budget_path(@budget.public_id))
      notice = result[:changed] ? "Moved the #{group.name} group." : "#{group.name} is already there."
      redirect_to users_budget_path(@budget.public_id), notice: notice, flash: { move_focus: "group-#{group.public_id}" }
    rescue PlanOrder::Refused => e
      refused(e, edit_users_budget_category_group_path(@budget.public_id, params[:public_id]), "group-#{params[:public_id]}")
    end

    private
      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end

      def find_group(public_id)
        @budget.category_groups.where(internal: false).find_by!(public_id: public_id.to_s)
      end

      def find_row(public_id)
        @budget.categories.find_by!(public_id: public_id.to_s) if public_id.present?
      end

      # The edit page's "Place after": the row that now follows it.
      def before_for(category, group)
        rows = group.categories.not_deleted.where(internal: false).where.not(id: category.id).in_plan_order.to_a
        token = params[:after].to_s
        return rows.first if token == "top:#{group.public_id}"

        index = rows.index { |row| row.public_id == token }
        raise PlanOrder::Refused, "Choose a place in #{group.name}, so nothing was moved." if index.nil?

        rows[index + 1]
      end

      def group_before_for(group)
        rows = @budget.category_groups.not_deleted.where(internal: false).where.not(id: group.id).in_plan_order.to_a
        token = params[:after].to_s
        return rows.first if token == "top"

        index = rows.index { |row| row.public_id == token }
        raise PlanOrder::Refused, "Choose a place in the plan, so nothing was moved." if index.nil?

        rows[index + 1]
      end

      # A refusal from the edit pages goes back to them; from the plan page it
      # goes back to the plan, which shows the stored order.
      def gone?(error)
        error.message == PlanOrder::GONE
      end

      def refused(error, edit_path, focus)
        # The edit page of a deleted row is a 404, so that refusal goes to the plan.
        target = params[:from] == "edit" && !gone?(error) ? edit_path : users_budget_path(@budget.public_id)
        redirect_to target, alert: error.message, flash: { move_focus: focus }
      end
  end
end
