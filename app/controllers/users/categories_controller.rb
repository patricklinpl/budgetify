module Users
  # Budget grid category actions (issue #56): set Assigned from a typed
  # expression, rename, hide or unhide, and delete with a replacement. The
  # current plan month is the only month shown; month navigation is not built.
  class CategoriesController < ApplicationController
    include MoneyNotice
    include PlanSnapshot
    layout "app_shell"

    before_action :set_budget
    before_action :set_category, except: :create

    # #56 CAT-01 (create half) [reference]: a group's Add Category (+) opens a
    # small popup; OK adds the category to that group at $0.00 and Cancel
    # writes nothing. The failure messages are the reference's: an empty name
    # reads "The category name is required." and a duplicate inside the group
    # reads "A category with this name already exists in this group", with the
    # popup kept open.
    def create
      group = @budget.category_groups.not_deleted.where(internal: false).find_by!(public_id: params[:category_group_public_id])
      # System-managed groups take no manual categories (#56 CAT-01
      # [engineering]): an unpaired category in Credit Card Payments would
      # break the one-payment-category-per-card invariant.
      raise ActiveRecord::RecordNotFound unless group.category_creation_allowed?
      name = params.dig(:category, :name).to_s.strip
      error = if name.empty?
        "The category name is required."
      elsif NameCheck.category_taken?(group, name)
        "A category with this name already exists in this group"
      end

      if error
        redirect_to users_budget_path(@budget.public_id, add_category: group.public_id), flash: {
          category_error: error, category_name: params.dig(:category, :name).to_s }
      else
        # The reference places the new category at the top of its group.
        group.categories.create!(budget: @budget, name: name, position: (group.categories.minimum(:position) || 1) - 1)
        redirect_to users_budget_path(@budget.public_id), notice: "Category added."
      end
    end

    # Assigned from the grid. A rejected expression re-renders the plan page
    # with the typed text kept in that row's field and an inline error, and
    # saves nothing (FRM-02, FRM-05).
    #
    # #409: an optional `month` ("YYYY-MM") names the current month or the
    # month after it. A malformed value is a 404; a well-formed month that is no
    # longer allowed (a page left open across a month change) redirects to the
    # plan with an alert. Neither writes anything. [engineering] The reply
    # returns to the page the editor was on.
    def assign
      month = assign_month
      return head :not_found if month.nil?
      return redirect_to users_budget_path(@budget.public_id), alert: "The month changed. Nothing was saved." if month == :refused

      text = params.dig(:assigned, :amount).to_s
      parsed = AssignedExpression.parse(text)
      return render_assign_error(text, parsed.error, month) if parsed.error

      saved = MoneyMove.assign!(budget: @budget, category: @category, month: month, amount: parsed.milliunits, user: Current.user, history: undo_history)
      return render_assign_error(text, "#{saved.errors.full_messages.to_sentence}.", month) if saved.errors.any?

      announce_undo_notice
      path = assign_page_path(month)
      keep_undo_history_for(path)

      redirect_with_money_notice path,
        "#{@category.name} assigned ", { "money" => @budget.currency_format.format_milliunits(parsed.milliunits) }, "."
    rescue MoneyMove::Refused => e
      render_assign_error(text, e.message, month)
    end

    # Quick assign (#409): one button of the quick-assign page sets or adds to
    # this category's Assigned in the month being viewed. The month rules are
    # the Assigned editor's: a malformed month is a 404 and a month that is no
    # longer allowed redirects with "The month changed".
    def quick_assign
      month = assign_month
      return head :not_found if month.nil?
      return redirect_to users_budget_path(@budget.public_id), alert: "The month changed. Nothing was saved." if month == :refused

      load_quick_assign(month)
    end

    def quick_assign_create
      month = assign_month
      return head :not_found if month.nil?
      return redirect_to users_budget_path(@budget.public_id), alert: "The month changed. Nothing was saved." if month == :refused

      expected = params[:expected_assigned].to_s.match?(/\A-?\d{1,15}\z/) ? params[:expected_assigned].to_i : nil
      applied = QuickAssign.apply!(budget: @budget, category: @category, month: month, key: params[:option].to_s, expected: expected,
        user: Current.user, history: undo_history)
      path = assign_page_path(month)
      unless applied.changed
        reason = applied.option.partial ? "There is nothing left in Ready to Assign." : "#{@category.name} already has that amount."
        return redirect_to path, alert: "#{reason} Nothing was changed."
      end

      announce_undo_notice
      keep_undo_history_for(path)
      redirect_with_money_notice path,
        "#{@category.name} assigned ", { "money" => @budget.currency_format.format_milliunits(applied.option.assigned) }, "."
    rescue QuickAssign::Refused => e
      load_quick_assign(month)
      @quick_assign_error = helpers.money_message([ e.message ])
      render :quick_assign, status: :unprocessable_entity
    end

    # Cover Overspending (#57 MONEY-04): full deficit coverage only. The page
    # lists sources that can cover the whole deficit; confirming moves it in
    # one transaction. A refusal changes nothing.
    def cover
      load_cover
    end

    def cover_create
      source = CoverOverspending.eligible(@budget).find_by(public_id: params[:source_id].to_s)
      begin
        expected = params[:expected_deficit].to_s.match?(/\A\d{1,15}\z/) ? params[:expected_deficit].to_i : nil
        amount = CoverOverspending.cover!(budget: @budget, target: @category, source: source, month: cover_month, user: Current.user, expected_deficit: expected, history: undo_history)
      rescue CoverOverspending::Refused => e
        load_cover
        @cover_error = helpers.money_message(e.parts + [ " Nothing was changed." ])
        return render(:cover, status: :unprocessable_entity)
      end
      announce_undo_notice
      keep_undo_history_for(users_budget_path(@budget.public_id))
      fmt = @budget.currency_format
      redirect_with_money_notice users_budget_path(@budget.public_id),
        "#{@category.name} overspending of ", { "money" => fmt.format_milliunits(amount) }, " covered from #{source.name}."
    end

    # Move money (#408): a chosen amount from this category to another or to
    # Ready to Assign, current month only. A refusal changes nothing and the
    # page keeps the typed amount and the chosen destination.
    def move
      load_move
    end

    def move_create
      @amount_text = params[:amount].to_s
      @destination_id = params[:destination_id].to_s
      begin
        destination = if @destination_id == "ready_to_assign"
          MoneyMove::READY_TO_ASSIGN
        else
          MoneyMove.destinations(@budget, @category).find_by(public_id: @destination_id)
        end
        month = Date.iso8601(params[:month].to_s) if params[:month].to_s.match?(/\A\d{4}-\d{2}-\d{2}\z/)
        amount = MoneyMove.move!(budget: @budget, source: @category, destination: destination, month: month, amount: MoneyMove.parse_amount(@amount_text),
          user: Current.user, history: undo_history)
      rescue MoneyMove::Refused, Date::Error => e
        load_move
        @move_error = helpers.money_message(e.is_a?(MoneyMove::Refused) ? e.parts + [ " Nothing was changed." ] : [ MoneyMove::MONTH_CHANGED, " Nothing was changed." ])
        return render(:move, status: :unprocessable_entity)
      end
      announce_undo_notice
      keep_undo_history_for(users_budget_path(@budget.public_id))
      to_name = destination == MoneyMove::READY_TO_ASSIGN ? "Ready to Assign" : destination.name
      redirect_with_money_notice users_budget_path(@budget.public_id),
        "Moved ", { "money" => @budget.currency_format.format_milliunits(amount) }, " from #{@category.name} to #{to_name}."
    end

    # Monthly target (#58 TARGET-01, partial): set the amount, assign the
    # remaining amount, delete the target. Current month only.
    def target
      load_target
    end

    def target_update
      @amount_text = params.dig(:target, :amount).to_s
      # Read the choices up front so a refused save re-renders with the user's
      # own selections (a server-side invalid amount must not reset them).
      @cadence = params.dig(:target, :cadence).presence || "monthly"
      @mode_text = params.dig(:target, :mode).presence || "set_aside"
      @weekday_text = params.dig(:target, :weekday).to_s unless @category.loan_paired?
      # #412: the yearly and custom choices, kept for a refused re-render like
      # the other choices. The server reads only the ones of the chosen cadence.
      @yearly_mode_text = params.dig(:target, :yearly_mode).presence || "set_aside"
      @yearly_date_text = params.dig(:target, :yearly_date)&.to_s&.scrub
      @custom_mode_text = params.dig(:target, :custom_mode).presence || "set_aside"
      @custom_date_text = params.dig(:target, :custom_date)&.to_s&.scrub
      @custom_has_date = params.dig(:target, :custom_has_date) == "1"
      @repeat_on = params.dig(:target, :repeat) == "1"
      @repeat_interval_text = params.dig(:target, :repeat_interval)&.to_s&.scrub
      parsed = AssignedExpression.parse(@amount_text)
      @debt_choices = submitted_debt_choices if @category.loan_paired?
      # [reference] an empty or zero amount on a monthly target: fixtures
      # targets/validation/*.json (#403). [inferred] the same wording for
      # weekly and debt targets. [engineering] a negative amount reads the same; other input the
      # parser refuses keeps the parser's message.
      if @amount_text.gsub(/[$\s]/, "").empty? || (parsed.milliunits && !parsed.milliunits.positive?)
        return render_target_error(MonthlyTarget::POSITIVE_AMOUNT_MESSAGE, field: true)
      end
      return render_target_error(parsed.error, field: true) if parsed.error

      begin
        if @category.loan_paired?
          # A loan-paired category's target is a Debt Payment Target (#66
          # LOAN-06; YNAB API defaults goal_type to DEBT there). #66 LOAN-08
          # Slice D: the payoff month ("2029-06") and the due day ("" is the
          # last day) persist with the amount [reference, captured
          # 2026-12-01: the payoff date survives the save].
          raw_payoff = params.dig(:target, :payoff_month).to_s
          payoff_month = nil
          if raw_payoff.present?
            payoff_month = begin
              Date.strptime(raw_payoff, "%Y-%m") if raw_payoff.match?(/\A\d{4}-\d{2}\z/)
            rescue Date::Error
              nil
            end
            # a malformed payoff month is a loud refusal, never a silent drop
            return render_target_error("Enter a valid payoff month.", field: true) if payoff_month.nil?
            return render_target_error("Choose a payoff month from this month on.", field: true) if payoff_month < cover_month.beginning_of_month
          end
          due_day_raw = params.dig(:target, :due_day).to_s
          due_day = nil
          if due_day_raw.present?
            due_day = due_day_raw.match?(/\A\d{1,2}\z/) ? due_day_raw.to_i : nil
            # a malformed or out-of-range due day is a loud refusal too
            return render_target_error("Choose a day of the month from 1 to 31.", field: true) if due_day.nil? || !due_day.between?(1, 31)
          end
          # the editor submits an amount and a payoff month that agree by
          # construction (each edit recomputes the other); a crafted POST
          # that disagrees is refused, checking both directions of the
          # editor's own rounding. [reference, captured 2026-12-01] a target
          # below the monthly interest never pays the loan off: the
          # reference editor WARNS but ACCEPTS it and stores no payoff date,
          # so a never-paying pair saves with the payoff month dropped
          # rather than refused.
          if payoff_month && debt_projection_never_pays?(@category, parsed.milliunits)
            payoff_month = nil
          elsif payoff_month && !debt_amount_matches_payoff?(@category, parsed.milliunits, payoff_month)
            return render_target_error("The amount and the payoff month don't agree; pick one of them again.", field: true)
          end
          MonthlyTarget.change_with_undo!(@category, history: undo_history) do
            MonthlyTarget.set_debt!(@category, parsed.milliunits, month: cover_month, payoff_month: payoff_month, due_day: due_day)
          end
        else
          case @cadence
          when "weekly"
            weekday = @weekday_text.match?(/\A[0-6]\z/) ? @weekday_text.to_i : nil
            return render_target_error("Choose a day of the week.") if weekday.nil?

            MonthlyTarget.change_with_undo!(@category, history: undo_history) do
              MonthlyTarget.set_weekly!(@category, parsed.milliunits, weekday: weekday, month: cover_month)
            end
          when "yearly"
            return render_target_error("Choose set aside another or refill up to.") unless %w[set_aside refill].include?(@yearly_mode_text)

            by_date = parse_target_date(@yearly_date_text)
            return render_target_error("Choose a valid date in the calendar.") unless by_date
            return render_target_error("Choose today or a later date.") if by_date < Date.current

            MonthlyTarget.change_with_undo!(@category, history: undo_history) do
              MonthlyTarget.set_yearly!(@category, parsed.milliunits, date: by_date, month: cover_month, refill: @yearly_mode_text == "refill")
            end
          when "custom"
            return render_target_error("Choose set aside, fill up to or have a balance of.") unless MonthlyTarget::CUSTOM_MODES.include?(@custom_mode_text)

            balance = @custom_mode_text == "balance"
            by_date = parse_target_date(@custom_date_text) if !balance || @custom_has_date
            return render_target_error("Choose a valid date in the calendar.") if (!balance || @custom_has_date) && by_date.nil?

            interval = nil
            if !balance && @repeat_on
              interval = @repeat_interval_text.to_s.match?(/\A\d{1,2}\z/) ? @repeat_interval_text.to_i : nil
              return render_target_error("Choose how many months between repeats (2 to 99).") unless interval&.between?(2, 99)
              return render_target_error("Choose today or a later date.") if by_date < Date.current
            end

            MonthlyTarget.change_with_undo!(@category, history: undo_history) do
              MonthlyTarget.set_custom!(@category, parsed.milliunits, mode: @custom_mode_text, month: cover_month, date: by_date, repeat_interval: interval)
            end
          when "monthly"
            # #58 TARGET-05: the monthly editor's observed next-month choices.
            return render_target_error("Choose what happens next month.") unless %w[set_aside refill].include?(@mode_text)

            MonthlyTarget.change_with_undo!(@category, history: undo_history) do
              MonthlyTarget.set!(@category, parsed.milliunits, month: cover_month, refill: @mode_text == "refill")
            end
          else
            return render_target_error("Choose how often the target repeats.")
          end
        end
      rescue MonthlyTarget::Refused => e
        return render_target_error(e.message, field: true)
      end
      redirect_to target_users_budget_category_path(@budget.public_id, @category.public_id), notice: "Target saved."
    end

    # #58 TARGET-02 [reference, captured 2026-12-14]: snooze treats the
    # category as if it had no target for the grid pill and Underfunded; the
    # panel and its Assign affordance stay live. Current month only.
    def target_snooze
      snoozed = params[:snoozed] == "1"
      MonthlyTarget.snooze!(@category, month: cover_month, snoozed: snoozed, history: undo_history)
      redirect_to target_users_budget_category_path(@budget.public_id, @category.public_id),
        notice: snoozed ? "Target snoozed for #{cover_month.strftime("%B")}." : "Target reactivated."
    rescue MonthlyTarget::Refused => e
      render_target_error(e.message)
    end

    def target_assign
      expected = params[:expected_remaining].to_s.match?(/\A\d{1,15}\z/) ? params[:expected_remaining].to_i : nil
      amount = MonthlyTarget.assign_remaining!(budget: @budget, category: @category, month: cover_month, user: Current.user, expected_remaining: expected)
      redirect_with_money_notice users_budget_path(@budget.public_id),
        "#{@category.name} assigned ", { "money" => helpers.money_with_exact(@budget.currency_format, amount, element: false) }, " more to meet its target."
    rescue MonthlyTarget::Refused => e
      render_target_error(e.message)
    end

    def target_destroy
      MonthlyTarget.change_with_undo!(@category, history: undo_history) { MonthlyTarget.clear!(@category) }
      redirect_to target_users_budget_category_path(@budget.public_id, @category.public_id), notice: "Target removed."
    end

    def edit
      @errors = []
      @name = @category.name
      load_removal
    end

    def update
      @name = params.dig(:category, :name).to_s.strip
      @errors = []
      # [reference] both messages: fixtures categories/rename_category/
      # {empty_name,duplicate_name}.json (#403).
      if @name.empty?
        @errors << "The category name is required."
      elsif @name.length > PlanLifecycle::MAX_NAME_LENGTH
        @errors << "Enter a name up to #{PlanLifecycle::MAX_NAME_LENGTH} characters."
      elsif NameCheck.category_taken?(@category.category_group, @name, record: @category)
        @errors << "A category with this name already exists in this group"
      end
      hidden = params.dig(:category, :hidden)
      @errors << "Choose whether the category is hidden." unless [ nil, "true", "false" ].include?(hidden)
      if @errors.any?
        load_removal
        return render(:edit, status: :unprocessable_entity)
      end

      attrs = { name: @name }
      attrs[:hidden] = hidden == "true" if hidden
      @category.update!(attrs)
      redirect_to users_budget_path(@budget.public_id), notice: "Category saved."
    end

    def destroy
      replacement = nil
      if params[:replacement_id].present?
        replacement = @budget.categories.find_by(public_id: params[:replacement_id])
        raise CategoryRemoval::Blocked, "Choose a replacement from the list." if replacement.nil?
      end
      result = CategoryRemoval.delete_category!(@category, replacement: replacement, return_assigned: params[:return_assigned] == "1",
        user: Current.user, digest: params[:impact_digest].to_s, history: undo_history)
      announce_undo_notice
      keep_undo_history_for(users_budget_path(@budget.public_id))
      notice = if replacement then "Category deleted. Everything moved to #{replacement.name}."
      elsif result[:assigned_months].positive? then "Category deleted. Assigned money returned to Ready to Assign."
      else "Category deleted."
      end
      notice += " #{CategoryRemoval.views_notice(result[:removed_views])}" if result[:removed_views].any?
      redirect_to users_budget_path(@budget.public_id), notice: notice
    rescue CategoryRemoval::Blocked => e
      @errors = [ e.message ]
      @selected = params[:replacement_id].to_s
      @removal_error = true
      @name = @category.name
      load_removal
      render :edit, status: :unprocessable_entity
    end

    private
      # The month an assignment is for: no `month` is the current month, "YYYY-MM"
      # may be the current or the next month. :refused for a well-formed month
      # that is neither; nil for a malformed value, an array or a hash.
      def assign_month
        current = Date.current.beginning_of_month
        return current unless params.key?(:month)

        token = params[:month]
        return unless token.is_a?(String) && token.match?(/\A[0-9]{4}-(0[1-9]|1[0-2])\z/)

        month = Date.iso8601("#{token}-01")
        month == current || month == current.next_month ? month : :refused
      end

      def assign_page_path(month)
        month > Date.current.beginning_of_month ? users_budget_path(@budget.public_id, month: month.strftime("%Y-%m")) : users_budget_path(@budget.public_id)
      end

      def render_assign_error(text, message, month = Date.current.beginning_of_month)
        # A category deleted by another request has no row to show the error in.
        unless Category.uncached { @budget.categories.not_deleted.exists?(id: @category.id) }
          return redirect_to assign_page_path(month), alert: "#{message} Nothing was changed."
        end

        @assign_error = { id: @category.public_id, text: text, message: "#{message} Nothing was changed." }
        response.set_header("X-Budgetify-Assignment-Rejected", "true")
        if month > Date.current.beginning_of_month
          load_snapshot_for(month)
          return render "users/budgets/month_snapshot", status: :unprocessable_entity
        end

        @month = Date.current.beginning_of_month
        @show_hidden = false
        @grid, @hidden_count = PlanGrid.build(@budget)
        @overspent_chip_count, @overspent_chip_kind = PlanGrid.overspent_chip(@grid, budget: @budget, month: Date.current.beginning_of_month)
        @view_rows = SavedView.ordered_rows(@budget)
        @saved_views = @view_rows.filter_map(&:third)
        render "users/budgets/show", status: :unprocessable_entity
      end

      def load_target
        @month = cover_month
        @assigned = MonthlyTarget.assigned(@category, @month)
        @remaining = MonthlyTarget.remaining(@category, @month)
        @snoozed = MonthlyTarget.snoozed?(@category, @month)
        if MonthlyTarget.weekly_on_day?(@category)
          @weekly_dates = MonthlyTarget.weekly_due_dates(@category, @month)
          @weekly_need = MonthlyTarget.weekly_month_need(@category, @month)
        end
        if MonthlyTarget.weekly?(@category) || MonthlyTarget.dated?(@category) || MonthlyTarget.have_balance?(@category)
          @auto_need = MonthlyTarget.auto_need(@category, @month)
        end
      end

      # #66 LOAN-08 Slice D: the editor's amount and payoff month agree when
      # either the amount is the exact inverse for the month count (a date
      # was picked last) or the amount's forward projection lands on the
      # payoff month (the amount was typed last). Anything else is a crafted
      # or stale pair. Mirrors debt_target_controller.js, including its
      # escrow handling (inverse on the full principal, projection net of
      # escrow).
      # What a refused Debt Payment Target form shows again for the due day
      # and the payoff month. A key is left out when its value was not
      # submitted or cannot be shown (malformed, out of range, a past
      # month), so the field falls back to the saved target. [engineering]
      def submitted_debt_choices
        choices = {}
        due_day = params.dig(:target, :due_day)&.to_s&.scrub
        if due_day == ""
          choices[:due_day] = nil
        elsif due_day&.match?(/\A\d{1,2}\z/) && due_day.to_i.between?(1, 31)
          choices[:due_day] = due_day.to_i
        end
        payoff = params.dig(:target, :payoff_month)&.to_s&.scrub
        if payoff == ""
          choices[:payoff_blank] = true
        elsif payoff&.match?(/\A\d{4}-(0[1-9]|1[0-2])\z/)
          month = Date.strptime(payoff, "%Y-%m")
          choices.merge!(payoff_month: month, payoff_blank: false) if month >= cover_month.beginning_of_month
        end
        choices
      end

      def debt_amount_matches_payoff?(category, amount, payoff_month)
        account = category.paired_loan_account
        return true unless account&.interest_rate && account&.minimum_payment

        principal = [ -account.balance, 0 ].max
        first = helpers.loan_first_payment_month(account)
        months = (payoff_month.year * 12 + payoff_month.month) - (first.year * 12 + first.month) + 1
        return false if months <= 0

        return true if amount == LoanPayoff.payment_for_months(principal: principal, rate_percent: account.interest_rate, months: months)

        projected = LoanPayoff.project(principal: principal, rate_percent: account.interest_rate, payment: amount - account.escrow.to_i)
        projected.status == :paid_off && projected.payoff_month(first) == payoff_month.beginning_of_month
      end

      # True when the amount (net of escrow) never pays the paired loan
      # off: at or below the exact unrounded monthly interest [reference,
      # captured 2026-12-01: equality never-pays, 48.75 at 9750 @ 6%].
      def debt_projection_never_pays?(category, amount)
        account = category.paired_loan_account
        return false unless account&.interest_rate && account&.minimum_payment

        LoanPayoff.warning_threshold?(principal: [ -account.balance, 0 ].max, rate_percent: account.interest_rate,
          payment: amount - account.escrow.to_i)
      end

      def parse_target_date(text)
        Date.iso8601(text.to_s) if text.to_s.match?(/\A\d{4}-\d{2}-\d{2}\z/)
      rescue Date::Error
        nil
      end

      def render_target_error(message, field: false)
        load_target
        @field_error = message if field
        @target_error = field ? "Nothing was changed." : "#{message} Nothing was changed."
        render :target, status: :unprocessable_entity
      end

      def cover_month
        Date.current.beginning_of_month
      end

      def load_quick_assign(month)
        @month = month
        @overview = QuickAssign.overview(@budget, @category, month)
        @options = QuickAssign.options(@budget, @category, month)
        @return_path = assign_page_path(month)
      end

      def load_move
        @month = cover_month
        @can_move = MoneyMove.source?(@budget, @category)
        funding = CreditCardFunding.new(@budget)
        @available = CoverOverspending.available(@budget, @category, @month, funding: funding)
        @destinations = MoneyMove.destinations(@budget, @category).preload(:month_categories).map do |destination|
          [ destination, CoverOverspending.available(@budget, destination, @month, funding: funding) ]
        end
        @ready_to_assign = ReadyToAssign.for(@budget, @month).total
        @amount_text ||= ""
        @destination_id ||= "ready_to_assign"
      end

      def load_cover
        @deficit = CoverOverspending.deficit(@budget, @category, cover_month)
        @sources = CoverOverspending.sources(@budget, @category, cover_month)
      end

      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end

      def set_category
        @category = @budget.categories.not_deleted.where(internal: false, payment_account_id: nil).find_by!(public_id: params[:public_id])
      end

      def load_removal
        begin
          @impact = CategoryRemoval.impact([ @category ])
        rescue CategoryRemoval::Blocked => e
          (@errors ||= []) << e.message unless @errors&.include?(e.message)
          @impact = CategoryRemoval.impact([ @category ], check: false)
        end
        @digest = CategoryRemoval.digest([ @category ])
        @state = CategoryRemoval.state(@impact)
        @replacements = CategoryRemoval.replacements(@budget, [ @category.id ])
      end
  end
end
