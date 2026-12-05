module Users
  # Net Worth export (#312): show asks first with the reference "Export Report"
  # wording, create downloads the CSV (one row per account, then Net Worth).
  # Same range and account filters as the page [engineering; unverified in the
  # reference]. Every lookup is scoped to the current user's plan. Read-only.
  class ReflectNetWorthExportsController < ApplicationController
    include ReflectFilters
    include NetWorthFilters

    layout "app_shell", only: :show

    before_action :set_budget, :set_net_worth_filters

    def show
    end

    def create
      report = ReportQuery.new(@budget, start_month: @start_month, end_month: @end_month)
      export = NetWorthExport.new(report, @budget, scoped_accounts)
      send_data export.csv, type: "text/csv", filename: export.filename, disposition: "attachment"
    end
  end
end
