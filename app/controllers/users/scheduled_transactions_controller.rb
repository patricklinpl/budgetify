module Users
  # Scheduled transaction editor (#61): create, edit and delete with Undo of
  # each; the rows list at the top of the account register. Writes follow the
  # JSON API's semantics: the date is the next occurrence and must be in the
  # future (at most five years ahead), payee text finds or creates one payee,
  # and saving recomputes date_next from the date. A scheduled row has no
  # balance or activity effect until it is entered (SCHED-01). Payee text
  # "To/From <account>" records a transfer schedule (same convention as the
  # ordinary transaction editor; the API's transfer_account semantics). Split
  # schedules are not in this editor: the API refuses to create them, and
  # editing one here is refused rather than clobbering its lines. Every lookup
  # is scoped to the current user's plan and this account; other ids are a 404.
  class ScheduledTransactionsController < ApplicationController
    layout "app_shell"

    # [engineering] wording for the frequency select and the register rows.
    FREQUENCY_LABELS = {
      "never" => "Never", "daily" => "Daily", "weekly" => "Weekly",
      "everyOtherWeek" => "Every other week", "twiceAMonth" => "Twice a month",
      "every4Weeks" => "Every 4 weeks", "monthly" => "Monthly",
      "everyOtherMonth" => "Every other month", "every3Months" => "Every 3 months",
      "every4Months" => "Every 4 months", "twiceAYear" => "Twice a year",
      "yearly" => "Yearly", "everyOtherYear" => "Every other year"
    }.freeze

    # [engineering] same transfer convention as the ordinary transaction
    # editor (Users::TransactionsController::TRANSFER_PREFIX).
    TRANSFER_PREFIX = Users::TransactionsController::TRANSFER_PREFIX

    before_action :set_budget
    before_action :set_account
    before_action :refuse_closed_account, only: %i[new create]
    before_action :set_scheduled, only: %i[edit update destroy]

    def new
      @form = blank_form
      @errors = []
      @field_errors = {}
    end

    def create
      @form = form_from_params
      @errors = validate(@form)
      return render_form(:new) if @errors.any? || @field_errors.any?

      @scheduled = @budget.scheduled_transactions.new(account: @account)
      ScheduledTransaction.transaction do
        return render_form(:new) unless assign_and_save(@scheduled)

        record_step(:create_scheduled, absent_image(@scheduled), sched_image(@scheduled))
      end
      announce_undo_notice
      redirect_to register_path, notice: "Scheduled transaction saved."
    end

    def edit
      if split?(@scheduled)
        redirect_to register_path, alert: "Split scheduled transactions can't be edited here."
        return
      end
      @form = form_from_scheduled(@scheduled)
      @errors = []
      @field_errors = {}
    end

    def update
      @form = form_from_params
      @errors = validate(@form)
      return render_form(:edit) if @errors.any? || @field_errors.any?

      if split?(@scheduled)
        redirect_to register_path, alert: "Split scheduled transactions can't be edited here."
        return
      end
      past = @date < Date.current
      ScheduledTransaction.transaction do
        # Lock and re-judge on the database row. A past-date edit enters an
        # occurrence, so a replayed identical PATCH (double submit, second tab)
        # must find the date the form was loaded with no longer current and
        # change nothing: one request, one occurrence, one balance effect.
        @scheduled.lock!
        if past && params[:expected_date].to_s != @scheduled.date_next.iso8601
          redirect_to register_path, alert: "That scheduled transaction was already entered or has changed. Reload the register to see its next date."
          return
        end
        before = sched_image(@scheduled)
        return render_form(:edit) unless assign_and_save(@scheduled)

        if past
          ScheduledEntry.new(@budget, history: undo_history).enter_past_dated!(@scheduled, before)
        else
          record_step(:edit_scheduled, before, sched_image(@scheduled.reload))
        end
      end
      announce_undo_notice
      redirect_to register_path, notice: "Scheduled transaction saved."
    end

    # SCHED-02: deleting removes the row and changes no balance; Undo restores
    # the schedule exactly (date_next included). The step holds only "sched"
    # images, so a stale check compares every guarded field before reverting.
    def destroy
      ScheduledTransaction.transaction do
        before = sched_image(@scheduled)
        @scheduled.update!(deleted: true)
        record_step(:delete_scheduled, before, sched_image(@scheduled.reload))
      end
      announce_undo_notice
      redirect_to register_path, notice: "Scheduled transaction deleted."
    end

    # SCHED-01/BOUNDARY-01/02 enter half: posts one uncleared transaction
    # dated today and advances the schedule, in one commit with its Undo step
    # (ScheduledEntry). A "never" schedule posts once and leaves the list; a
    # transfer schedule posts the pair. What the audit did not ground is
    # refused, not guessed. The lookup includes deleted rows of this plan and
    # account so a replayed Enter Now on an entered "never" schedule gets the
    # engine's "already entered" alert instead of a 404 [engineering].
    def enter_now
      @scheduled = @budget.scheduled_transactions.find_by!(public_id: params[:public_id], account_id: @account.id)
      ScheduledEntry.new(@budget, history: undo_history).enter_now!(@scheduled, expected: params[:expected_date])
      announce_undo_notice
      redirect_to register_path, notice: "Entered the scheduled transaction."
    rescue ScheduledEntry::Unsupported => error
      redirect_to register_path, alert: error.message
    end

    private
      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end

      def set_account
        @account = @budget.accounts.not_deleted.find_by!(public_id: params[:account_public_id])
      end

      # Same rule as the register: no new schedule on a closed account. Existing ones stay editable.
      def refuse_closed_account
        redirect_to register_path, alert: "A closed account can't take new scheduled transactions." if @account.closed?
      end

      def set_scheduled
        @scheduled = @budget.scheduled_transactions.not_deleted.find_by!(public_id: params[:public_id], account_id: @account.id)
      end

      def register_path
        users_budget_account_transactions_path(@budget.public_id, @account.public_id)
      end

      def render_form(template)
        render template, status: :unprocessable_entity
      end

      def blank_form
        # A scheduled date must be in the future, so the editor starts tomorrow.
        { date: Date.current.tomorrow.iso8601, frequency: "monthly", payee: "", category_id: "", memo: "", outflow: "", inflow: "" }
      end

      def form_from_params
        raw = params[:scheduled_transaction]
        raw = raw.is_a?(ActionController::Parameters) ? raw.permit(:date, :frequency, :payee, :category_id, :memo, :outflow, :inflow) : ActionController::Parameters.new.permit
        { date: raw[:date].to_s, frequency: raw[:frequency].to_s, payee: raw[:payee].to_s.strip, category_id: raw[:category_id].to_s, memo: raw[:memo].to_s, outflow: raw[:outflow].to_s.strip, inflow: raw[:inflow].to_s.strip }
      end

      def form_from_scheduled(scheduled)
        amount = scheduled.amount.to_i
        {
          date: scheduled.date_next.iso8601, frequency: scheduled.frequency, payee: scheduled.transfer_account ? "#{TRANSFER_PREFIX}#{scheduled.transfer_account.name}" : scheduled.payee&.name.to_s,
          category_id: scheduled.category&.public_id.to_s, memo: scheduled.memo.to_s,
          outflow: amount.negative? ? plain_money(-amount) : "", inflow: amount.positive? ? plain_money(amount) : ""
        }
      end

      def plain_money(milliunits)
        format("%.2f", milliunits / 1000.0)
      end

      # Field-level errors stay in @field_errors by key; the returned list is
      # for everything else. Nothing is saved while either has an entry.
      # SCHED-04 [reference, observed 2026-11-29]: editing a schedule to a past
      # date enters that occurrence at once. Only the observed shape is allowed:
      # an edit (not a new schedule), a plain repeating schedule, a date before
      # today whose next step lands after today. Everything else keeps the
      # future-date rule.
      def enterable_past_date?(form, date)
        return false unless @scheduled&.persisted? && date < Date.current
        return false if form[:payee].to_s.downcase.start_with?(TRANSFER_PREFIX.downcase)

        following = ScheduledTransaction.step_after(form[:frequency], date, date) if ScheduledTransaction::FREQUENCIES.include?(form[:frequency])
        following.present? && following > Date.current
      end

      def validate(form)
        @field_errors = {}
        errors = []
        @date = nil
        if form[:date].blank?
          errors << "Enter a date."
        else
          @date = begin
            Date.iso8601(form[:date])
          rescue ArgumentError, TypeError
            nil
          end
          if @date.nil?
            errors << "The date is not valid; use ISO format (e.g. 2016-12-01)."
          elsif @date > Date.current.advance(years: 5) || (@date <= Date.current && !enterable_past_date?(form, @date))
            errors << "The date must be in the future and no more than five years ahead."
          end
        end
        @amounts = {}
        %i[outflow inflow].each do |key|
          next if form[key].blank?

          parsed = AssignedExpression.parse(form[key])
          if parsed.error
            @field_errors[key] = parsed.error
          elsif parsed.milliunits.negative?
            @field_errors[key] = "Enter a positive amount"
          else
            @amounts[key] = parsed.milliunits
          end
        end
        errors << "Enter an outflow or an inflow, not both." if form[:outflow].present? && form[:inflow].present?
        errors << "Choose a frequency from the list." unless ScheduledTransaction::FREQUENCIES.include?(form[:frequency])
        errors << "Choose a category from the list." if form[:category_id].present? && category_options.none? { |category| category.public_id == form[:category_id] }
        errors << "Payee must be 200 characters or fewer." if form[:payee].length > 200
        errors << "Memo must be 500 characters or fewer." if form[:memo].length > 500
        if form[:payee].downcase.start_with?(TRANSFER_PREFIX.downcase)
          matches = transfer_matches(form)
          errors << "There is no other open account with that name. Choose a To/From entry from the list." if matches.empty?
          errors << "More than one open account has that name, so the transfer would be ambiguous. Rename one of the accounts first." if matches.size > 1
        end
        errors
      end

      # Mirrors the JSON API's save semantics. A failed save rolls the payee
      # creation back with it, so no orphan payee survives a validation error.
      # requires_new is load-bearing: create and update wrap this in an outer
      # transaction (write + Undo step in one commit), and a plain joined
      # transaction would let the Rollback bubble to the outer block, which
      # commits, orphaning the payee and reporting "saved".
      def assign_and_save(scheduled)
        ScheduledTransaction.transaction(requires_new: true) do
          scheduled.date_first = @date
          scheduled.frequency = @form[:frequency]
          scheduled.amount = @amounts[:inflow].to_i - @amounts[:outflow].to_i
          scheduled.memo = @form[:memo].presence
          if (target = transfer_target(@form))
            # API semantics: the payee is the account's transfer payee and the
            # category is replaced (the form disables it).
            scheduled.transfer_account = target
            scheduled.payee = target.transfer_payee
            scheduled.category = nil
          else
            scheduled.transfer_account = nil
            scheduled.payee = @form[:payee].present? ? @budget.payees.not_deleted.find_or_create_by!(name: @form[:payee], budget: @budget) : nil
            scheduled.category = @form[:category_id].present? ? category_options.find { |category| category.public_id == @form[:category_id] } : nil
          end
          @date < Date.current ? scheduled.date_next = scheduled.date_first : scheduled.recompute_date_next!
          unless scheduled.save
            @errors = [ scheduled.errors.full_messages.to_sentence ]
            raise ActiveRecord::Rollback
          end
          true
        end
      end

      def sched_image(scheduled)
        { scheduled.id.to_s => scheduled.attributes.slice(*UndoSnapshot::SCHED_FIELDS).as_json }
      end

      # Undo of create: the "before" is the same image marked deleted, since
      # scheduled rows are only ever soft-deleted (UndoSnapshot's rule for
      # rows that did not exist when the step began).
      def absent_image(scheduled)
        { scheduled.id.to_s => sched_image(scheduled).fetch(scheduled.id.to_s).merge("deleted" => true) }
      end

      def record_step(kind, before, after)
        undo_history&.record!(
          kind: kind,
          before: { "tx" => {}, "sub" => {}, "sched" => before },
          after: { "tx" => {}, "sub" => {}, "sched" => after }
        )
      end

      def split?(scheduled)
        scheduled.scheduled_sub_transactions.not_deleted.any?
      end

      # "To/From <account>" names another open account of this plan. Text that
      # starts with "To/From " and names none is refused, not saved as a payee.
      def transfer_target(form)
        matches = transfer_matches(form)
        matches.first if matches.one?
      end

      def transfer_matches(form)
        text = form[:payee].to_s
        return [] unless text.downcase.start_with?(TRANSFER_PREFIX.downcase)

        wanted = text[TRANSFER_PREFIX.length..].strip.downcase
        matches = transfer_accounts.select { |account| account.name.downcase == wanted }
        # Editing keeps an existing transfer's current target valid even after
        # that account was closed; only choosing a newly closed account is refused.
        current = @scheduled&.transfer_account
        matches = [ current ] if matches.empty? && current && current.name.downcase == wanted
        matches
      end

      # What the Category field shows for a transfer: the card's payment
      # category (from either side) or "Category not needed".
      def transfer_category_label(target)
        card = [ target, @account ].find(&:credit?)
        card ? "Credit Card Payments: #{card.name}" : "Category not needed"
      end
      helper_method :transfer_category_label

      def transfer_accounts
        # Only open accounts can receive a transfer; closed ones are not offered.
        @transfer_accounts ||= @budget.accounts.not_deleted.where(closed: false).where.not(id: @account.id).order(:name).to_a
      end
      helper_method :transfer_accounts

      # #397 [reference: fixtures/undocumented/transactions/add/inflow_rta.json]
      # Offer "Inflow: Ready to Assign" for on-budget cash accounts only; cards/LOC
      # must not offer or accept it (wrong amount counted until #399).
      def inflow_category_option
        return nil unless @account.on_budget? && %w[checking savings cash].include?(@account.type)

        @budget.categories.not_deleted.find_by(internal: true, name: Budget::INFLOW_CATEGORY_NAME)
      end

      def category_options
        @category_options ||= begin
          options = @budget.categories.not_deleted.where(internal: false, payment_account_id: nil).order(:name).to_a
          inflow = inflow_category_option
          inflow ? ([ inflow ] + options) : options
        end
      end
      helper_method :category_options, :inflow_category_option

      def frequency_options
        ScheduledTransaction::FREQUENCIES.map { |frequency| [ FREQUENCY_LABELS.fetch(frequency), frequency ] }
      end
      helper_method :frequency_options
  end
end
