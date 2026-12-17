module Api
  module V1
    # YNAB month endpoints (spec: MonthSummariesResponse,
    # MonthDetailResponse). Months carry the budgeting rollups computed
    # from the plan's per-month category amounts. Nested under
    # /v1/plans/:plan_id.
    class MonthsController < BaseController
      before_action :set_plan
      before_action :set_month, only: :show

      # GET /v1/plans/:plan_id/months - { data: { months: [MonthSummary], server_knowledge } }.
      # Months run from the plan's first month through the current month,
      # plus any earlier month with explicit amounts. Supports
      # last_knowledge_of_server delta requests (spec:
      # MonthSummariesResponse; see #delta_months).
      def index
        render_data({
          months: MonthSerializer.summaries(plan, delta_months),
          server_knowledge: plan.server_knowledge
        })
      end

      # GET /v1/plans/:plan_id/months/:month - { data: { month: MonthDetail } }
      # with every category's amounts specific to the requested month.
      # "current" resolves to the current calendar month; future months
      # get a 400 (spec: months endpoints).
      def show
        return if @month.nil?

        render_data({ month: MonthSerializer.detail_as_json(plan, @month) })
      end

      private
        # "current" resolves to the current calendar month (UTC); otherwise
        # an ISO plan month (first of month). Invalid or future months get
        # a 400 (spec: 400 on the month endpoints).
        def set_month
          current = Date.current.beginning_of_month
          if params[:month] == "current"
            @month = current
            return
          end

          @month = Date.iso8601(params[:month]).beginning_of_month
          if @month > current
            render_api_error(:bad_request, "The month cannot be in the future.", id: "400", name: "bad_request")
            @month = nil
          elsif @month < plan.first_month
            # Months before the plan's first month do not exist (spec:
            # getPlanMonth 404 "The plan month was not found").
            render_api_error(:not_found, "The plan month was not found.", id: "404.2", name: "resource_not_found")
            @month = nil
          end
        rescue ArgumentError, TypeError
          render_api_error(:bad_request, "The month is not valid; use ISO format (e.g. 2016-12-01) or \"current\".", id: "400", name: "bad_request")
          @month = nil
        end

        def plan_months
          months = []
          month = plan.first_month
          while month <= plan.last_month
            months << month
            month = month.next_month
          end
          months
        end

        # When anything a month summary can depend on changed after
        # last_knowledge_of_server, the delta is the whole list; otherwise it
        # is empty [engineering]. Ready to Assign carries forward, so later
        # months change with an earlier one, and a row moved to another date
        # leaves no trace of its old month, so the earliest changed month
        # cannot be found from the rows (#426). What YNAB returns here is
        # [unverified]; its spec only says changed entities are included.
        #
        # A non-empty delta replaces the client's list. A month leaves the
        # list when its only row was uncategorized and is deleted or moved,
        # and no deleted month is returned for it (the spec's
        # MonthSummaryBase.deleted), so merging by month would keep it.
        #
        # Known limit: when a new calendar month starts and nothing was
        # written, the delta is empty although the full list has one more
        # month.
        def delta_months
          knowledge = params[:last_knowledge_of_server]
          return plan_months if knowledge.blank? || months_changed_since?(knowledge.to_i)

          []
        end

        # Month summaries are computed from transactions, split lines,
        # categories (an assigned amount stamps its category) and accounts,
        # soft-deleted rows included. Month notes (the `note` of a summary,
        # #453) and the currency format have no knowledge of their own and
        # stamp the plan's internal category (Budget#stamp_month_summaries!).
        # Payees, payee locations and scheduled transactions do not affect a
        # summary.
        def months_changed_since?(knowledge)
          changed = ((knowledge + 1)..)
          plan.transactions.where(knowledge: changed).exists? ||
            plan.categories.where(knowledge: changed).exists? ||
            plan.accounts.where(knowledge: changed).exists? ||
            SubTransaction.where(knowledge: changed, transaction_id: plan.transactions.select(:id)).exists?
        end
    end
  end
end
