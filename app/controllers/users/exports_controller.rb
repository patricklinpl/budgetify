module Users
  # Export Plan (#62 EXPORT-01): show asks first with the reference wording,
  # create downloads a ZIP with Plan.csv and Register.csv. Every lookup is
  # scoped to the current user's plan; other ids are a 404. Read-only.
  class ExportsController < ApplicationController
    layout "app_shell", only: :show

    before_action :set_budget

    def show
    end

    def create
      export = PlanExport.new(@budget)
      send_data export.zip, type: "application/zip", filename: export.zip_filename, disposition: "attachment"
    end

    private
      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end
  end
end
