module Users
  # Income v Expense export (#312): show asks first with the reference "Export
  # Report" wording, create downloads the CSV. Same filter handling as the
  # report page. Every lookup is scoped to the current user's plan. Read-only.
  class ReflectIncomeExpenseExportsController < ApplicationController
    include ReflectFilters

    layout "app_shell", only: :show

    before_action :set_budget, :set_reflect_filters

    def show
    end

    def create
      export = IncomeExpenseExport.new(build_report, @budget)
      send_data export.csv, type: "text/csv", filename: export.filename, disposition: "attachment"
    end
  end
end
