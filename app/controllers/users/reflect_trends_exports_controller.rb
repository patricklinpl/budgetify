module Users
  # Spending Trends export (#312): show asks first with the reference "Export
  # Report" wording, create downloads the ZIP (grid CSV plus transactions CSV).
  # The current filters carry through from the report page [engineering; whether
  # the reference export follows the filters is [unverified]]. Every lookup is
  # scoped to the current user's plan. Read-only.
  class ReflectTrendsExportsController < ApplicationController
    include ReflectFilters

    layout "app_shell", only: :show

    before_action :set_budget, :set_reflect_filters

    def show
    end

    def create
      export = TrendsExport.new(build_report, @budget)
      send_data export.zip, type: "application/zip", filename: export.zip_filename, disposition: "attachment"
    end
  end
end
