module Users
  class PlanMonthNotesController < ApplicationController
    def update
      budget = Current.user.budgets.not_deleted.find_by!(public_id: params[:budget_public_id])
      token = params[:month]
      return head :not_found unless token.is_a?(String) && token.match?(/\A[0-9]{4}-(0[1-9]|1[0-2])\z/)

      month = Date.iso8601("#{token}-01")
      current = Date.current.beginning_of_month
      return head :not_found unless month.between?(budget.first_month, current)

      body = params[:note].is_a?(ActionController::Parameters) ? params[:note][:body] : nil
      return head :unprocessable_entity unless body.is_a?(String) && body.length <= PlanMonthNote::MAX_LENGTH

      body = body.gsub(/\r\n?/, "\n")
      notes = budget.plan_month_notes
      PlanMonthNote.transaction do
        if body.blank?
          budget.stamp_month_summaries! if notes.where(month: month).delete_all.positive?
        elsif notes.find_by(month: month)&.body != body
          notes.upsert({ month: month, body: body }, unique_by: %i[budget_id month])
          budget.stamp_month_summaries!
        end
      end

      path = users_budget_path(budget.public_id, month: (token unless month == current))
      keep_undo_history_for(path) if month == current
      redirect_to path, notice: "Month note saved.", status: :see_other
    end
  end
end
