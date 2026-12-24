module Users
  # Plan list, plan creation, plan settings and Fresh Start (issue #54).
  # Plans are private to their owner: every lookup is scoped to the current
  # user, and nothing here shares a plan.
  class BudgetsController < ApplicationController
    include PlanSnapshot

    rescue_from PlanSubmission::Conflict do
      render plain: "This form cannot be reused. Open a new form to start another plan.", status: :conflict
    end

    layout "app_shell", only: %i[show settings update fresh_start moves]

    before_action :set_budget, only: %i[show settings update fresh_start moves]

    # View All Plans. ?new=1 (the plan menu's Create New Plan) puts focus in
    # the new plan name field.
    def index
      @budgets = Current.user.budgets.not_deleted.order(:name)
      @focus_new_plan = params[:new] == "1"
      load_new_plan_origin if @focus_new_plan
    end

    def show
      @current_plan_month = Date.current.beginning_of_month
      @first_plan_month = @budget.first_month
      @last_plan_navigation_month = @current_plan_month.next_month
      if params.key?(:month)
        month = parse_snapshot_month
        return head :not_found if month.nil? || params[:account].present?
        load_snapshot_for(month)
        return render :month_snapshot
      end

      # Selected account is shell state carried in the URL so it survives Turbo
      # navigation. Scoped to this plan; unknown ids are a 404.
      if params[:account].present?
        @selected_account = @budget.accounts.not_deleted.find_by!(public_id: params[:account])
      else
        load_grid
      end
    end

    def moves
      scope = @budget.money_movements.not_deleted
      @actors = User.where(id: scope.select(:performed_by_user_id)).order(:email_address)
      @kind = params[:kind].in?(%w[moved assigned]) ? params[:kind] : "all"
      @actor = params[:actor].presence
      @actor = "unknown" if @actor && !@actor.is_a?(String)
      scope = scope.of_kind(@kind)
      if @actor
        @selected_actor = @actors.find { |user| user.public_id == @actor }
        scope = @selected_actor ? scope.where(performed_by_user: @selected_actor) : scope.none
      end
      @moves_total = scope.count
      @moves = scope.includes(:from_category, :to_category, :performed_by_user)
        .order(moved_at: :desc, id: :desc).limit(100)
    end

    def create
      name = PlanLifecycle.clean_name(budget_params[:name])
      if name
        created = submit_plan { PlanLifecycle.create_plan(Current.user, name: name) }
        redirect_to users_budget_path(created.public_id), notice: "Plan created."
      else
        @budgets = Current.user.budgets.not_deleted.order(:name)
        @new_plan_name = budget_params[:name].to_s.strip
        @new_plan_error = name_error(@new_plan_name)
        load_new_plan_origin
        render :index, status: :unprocessable_entity
      end
    end

    def settings
      @form = form_from_budget
      @errors = []
    end

    # Saves the name and formats together or not at all. Cancel on the page
    # is a plain link back to the plan, so nothing is saved.
    def update
      attrs = budget_params.permit(:name, :date_format, currency_format: {})
      @form = form_from_params(attrs)
      @errors = []
      unless PlanLifecycle.clean_name(@form[:name])
        error = name_error(@form[:name])
        @errors << error
        @blank_plan_name_error = error if @form[:name].blank?
      end
      @errors << "Choose a supported date format." unless PlanLifecycle::DATE_FORMATS.include?(@form[:date_format])
      format, format_errors = CurrencyFormat.build(typed_currency_values(@form[:currency_format]), base: @budget.currency_format)
      @errors.concat(format_errors)

      if @errors.empty?
        @budget.update!(name: PlanLifecycle.clean_name(@form[:name]), date_format: @form[:date_format], currency_format: format.storage_json)
        redirect_to settings_users_budget_path(@budget.public_id), notice: "Plan settings saved."
      else
        render :settings, status: :unprocessable_entity
      end
    end

    def fresh_start
      raw_name = budget_params[:name]
      raw_name = nil unless raw_name.is_a?(String) && raw_name.present?
      name = PlanLifecycle.clean_name(raw_name)
      unless name
        @form = form_from_budget
        @errors = [ name_error(raw_name) ]
        return render :settings, status: :unprocessable_entity
      end

      fresh = submit_plan(source: @budget) { |source| PlanLifecycle.fresh_start(source, name: name) }
      redirect_to users_budget_path(fresh.public_id),
        notice: "Fresh Start created a new plan. The original is kept as #{@budget.reload.name}."
    rescue PlanLifecycle::UnsupportedCarry => e
      @form = form_from_budget
      @errors = [ "Fresh Start was not run, and nothing changed. #{e.blockers.size} scheduled transaction(s) use a deleted account or a deleted category and cannot carry over unchanged. Fix or delete them first." ]
      render :settings, status: :unprocessable_entity
    end

    private
      def submit_plan(source: nil, &operation)
        # Forms opened before deployment have no intent.
        return operation.call(source) unless params.key?(:plan_intent)

        PlanSubmission.submit(Current.user, token: params[:plan_intent], name: budget_params[:name], source: source, &operation)
      end

      # The menu passes a plan ID, never a return URL. Only an owned plan can
      # be the destination, including after a rejected form submission.
      def load_new_plan_origin
        id = params[:from_plan]
        @new_plan_origin = @budgets.find_by(public_id: id) if id.is_a?(String) && id.present?
      end

      # #59 VIEW-06 [reference]: month navigation includes the immediate next
      # month (fixtures/undocumented/views/month_navigation). [engineering]
      # Only the bare path opens the editable current month.
      def parse_snapshot_month
        value = params[:month]
        return unless value.is_a?(String) && value.match?(/\A[0-9]{4}-(0[1-9]|1[0-2])\z/)

        month = Date.iso8601("#{value}-01")
        month if month != @current_plan_month && month.between?(@first_plan_month, @last_plan_navigation_month)
      end

      # A past month's read-only URL does not rotate or prune the active edit
      # history. The next month has an editor, so a reload of it rotates as a
      # reload of the plan page does. [reference] undo_tracking.rb
      def document_load?
        return false if action_name == "show" && past_month_param?

        super
      end

      def past_month_param?
        value = params[:month]
        value.is_a?(String) && value.match?(/\A[0-9]{4}-(0[1-9]|1[0-2])\z/) && Date.iso8601("#{value}-01") < Date.current.beginning_of_month
      end

      def load_grid
        @month = Date.current.beginning_of_month
        @show_hidden = params[:hidden] == "1"
        @grid, @hidden_count = PlanGrid.build(@budget, show_hidden: @show_hidden)
        editable_groups = @budget.category_groups.editable_in_plan
        @editable_group_ids = editable_groups.pluck(:id).to_set
        @hidden_group_count = editable_groups.where(hidden: true).count
        @saved_views = @budget.saved_views.to_a
        @view_rows = SavedView.ordered_rows(@budget, @saved_views)
        @saved_views = @view_rows.filter_map(&:third)
        @active_view = @budget.saved_views.find_by!(public_id: params[:view]) if params[:view].present?
        # The December 14 New View capture shows all rows until a category is selected.
        view_category_ids = @active_view&.saved_view_categories&.pluck(:category_id).presence
        @plan_summary = PlanFigures.build(@budget, PlanGrid.build(@budget, show_hidden: true).first,
          view_category_ids: view_category_ids)
        # Count before the preset filters run so switching chips doesn't change the count.
        # A saved view or Show Hidden keeps its former chip until its scope is verified.
        unless @active_view || @show_hidden
          @overspent_chip_count, @overspent_chip_kind = PlanGrid.overspent_chip(@grid, budget: @budget, month: @month)
        end
        @filter = PlanGrid::FILTER_LABELS.key?(params[:filter]) ? params[:filter] : "all"
        @view_hidden = 0
        @grid, @view_hidden = PlanGrid.restrict_to(@grid, view_category_ids) if view_category_ids
        @filtered_out = 0
        @grid, @filtered_out = PlanGrid.filter(@grid, @filter, month: @month) unless @filter == "all"
      end

      def set_budget
        @budget = Current.user.budgets.not_deleted.find_by!(public_id: params[:public_id])
      end

      def budget_params
        raw = params[:budget]
        raw.is_a?(ActionController::Parameters) ? raw : ActionController::Parameters.new
      end

      def name_error(name)
        # [reference] fixture plan_settings/rename/empty_name.json (#403).
        return "The plan name is required." if name.to_s.strip.empty?

        "Enter a plan name of up to #{PlanLifecycle::MAX_NAME_LENGTH} characters."
      end

      def form_from_budget
        { name: @budget.name, date_format: @budget.date_format, currency_format: @budget.currency_format.storage_json.except("example_format") }
      end

      def form_from_params(attrs)
        { name: attrs[:name].to_s.strip, date_format: attrs[:date_format].to_s,
          currency_format: attrs[:currency_format].respond_to?(:to_h) ? attrs[:currency_format].to_h : {} }
      end

      # Form fields arrive as strings; convert only values that parse so
      # anything else reaches the same validation as the API and is rejected.
      def typed_currency_values(values)
        values = values.to_h.stringify_keys
        values["decimal_digits"] = Integer(values["decimal_digits"], 10) if values["decimal_digits"].to_s.match?(/\A\d+\z/)
        %w[symbol_first display_symbol].each do |key|
          values[key] = values[key] == "true" if %w[true false].include?(values[key])
        end
        values
      end
  end
end
