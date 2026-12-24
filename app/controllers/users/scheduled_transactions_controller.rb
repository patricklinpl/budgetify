module Users
  # Scheduled transaction editor (#61): create, edit and delete with Undo of
  # each; the rows list at the top of the account register. Writes follow the
  # JSON API's semantics: the date is the next occurrence (within the last five
  # years and at most five years ahead) and payee text finds or creates one payee. Unlike the API, a date of
  # today or earlier is accepted and posts that occurrence at once (#406). An
  # edit that changes neither the date nor the frequency keeps the schedule's
  # dates (#427). A future scheduled row has no balance or activity effect
  # until it is entered (SCHED-01). Payee text
  # "To/From <account>" or "Payment: <loan>" records a transfer schedule (read
  # by TransferPayeeText, as in the ordinary transaction editor; the API's transfer_account semantics).
  # A split schedule (#407) is edited here for its date, frequency, payee and
  # memo; its amount and lines are edited in ScheduledSplitsController, and an
  # update from a form that showed it differently (split or not), or that
  # carries an amount or category for a split, is refused as a stale form. Every lookup is scoped to the
  # current user's plan and this account; other ids are a 404.
  class ScheduledTransactionsController < ApplicationController
    include TransferPayeeText
    include ScheduledPayeeText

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

    STALE_FORM = "That scheduled transaction was already entered or has changed. Reload the register to see its next date.".freeze

    DATE_RANGE = "The date must be within the last five years and no more than five years ahead.".freeze

    before_action :set_budget
    before_action :set_account
    before_action :refuse_closed_account, only: %i[new create]
    before_action :set_scheduled, only: %i[edit destroy]
    before_action :set_scheduled_for_update, only: :update

    def new
      @form = blank_form
      @errors = []
      @field_errors = {}
    end

    def create
      @form = form_from_params
      @errors = validate(@form)
      return render_form(:new) if @errors.any? || @field_errors.any?

      submission = ScheduleSubmission.new(@budget, @account, params[:submission_id], **@form.slice(:frequency, :payee, :category_id, :memo), date: @date, amounts: @amounts)
      @scheduled = @budget.scheduled_transactions.new(account: @account, public_id: submission.public_id)
      ScheduledTransaction.transaction do
        if (repeated = submission.repeat_flash("Scheduled transaction saved."))
          redirect_to register_path, repeated
          return
        end
        return render_form(:new) unless assign_and_save(@scheduled)

        if @date > Date.current
          record_step(:create_scheduled, absent_image(@scheduled), sched_image(@scheduled))
        else
          post_saved!(absent_image(@scheduled), :create_scheduled)
        end
      end
      announce_undo_notice
      redirect_to register_path, notice: "Scheduled transaction saved."
    rescue ScheduledEntry::Unsupported, TransactionWriter::Invalid => e
      @scheduled = nil
      @errors = [ e.message ]
      render_form(:new)
    end

    def edit
      @form = form_from_scheduled(@scheduled)
      @errors = []
      @field_errors = {}
    end

    def update
      @form = form_from_params
      if stale_form?
        redirect_to register_path, alert: STALE_FORM
        return
      end
      @errors = validate(@form)
      return render_form(:edit) if @errors.any? || @field_errors.any?

      ScheduledTransaction.transaction do
        # Re-judge on the database row. A past-date edit enters an occurrence,
        # so a replayed identical PATCH (double submit, second tab) must find
        # the date the form was loaded with no longer current and change
        # nothing: one request, one occurrence, one balance effect. An
        # untouched date from a form that is now stale is refused too, or it
        # would move the schedule back onto an occurrence already entered.
        @scheduled.lock!
        if @scheduled.deleted
          redirect_to register_path, alert: ScheduledEntry::ALREADY_GONE
          return
        end
        # Split in another tab since the form was checked: nothing of the form is trusted.
        if @scheduled.split? != split?
          redirect_to register_path, alert: STALE_FORM
          return
        end
        keep_dates = untouched_dates?
        due = !keep_dates && @date <= Date.current
        expected = params[:expected_date].to_s
        stale = expected != @scheduled.date_next.iso8601 && (due || expected == @date.iso8601)
        if stale
          redirect_to register_path, alert: STALE_FORM
          return
        end
        unless range_exempt? || date_in_range?
          @errors = [ DATE_RANGE ]
          return render_form(:edit)
        end
        before = sched_image(@scheduled)
        return render_form(:edit) unless assign_and_save(@scheduled, keep_dates: keep_dates)

        if due
          post_saved!(before, :edit_scheduled)
        else
          record_step(:edit_scheduled, before, sched_image(@scheduled.reload))
        end
      end
      announce_undo_notice
      redirect_to register_path, notice: "Scheduled transaction saved."
    rescue ScheduledEntry::Unsupported, TransactionWriter::Invalid => e
      # The rollback leaves the assigned values on the object; the form needs the saved row.
      @scheduled.reload
      @errors = [ e.message ]
      render_form(:edit)
    end

    # SCHED-02: deleting removes the row and changes no balance; Undo restores
    # the schedule exactly (date_next included). The step holds only "sched"
    # images, so a stale check compares every guarded field before reverting.
    def destroy
      ScheduledTransaction.transaction do
        # #472 reloads the row inside the write transaction, as update does: the
        # Undo step's before image must show a date a posting has already advanced.
        @scheduled.lock!
        before = sched_image(@scheduled)
        @scheduled.update!(deleted: true)
        record_step(:delete_scheduled, before, sched_image(@scheduled.reload))
      end
      announce_undo_notice
      redirect_to register_path, notice: "Scheduled transaction deleted."
    end

    # SCHED-01/BOUNDARY-01/02 enter half: posts one uncleared transaction
    # dated today (a due or overdue schedule: dated its own date, #398) and
    # advances the schedule, in one commit with its Undo step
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
    rescue ScheduledEntry::Unsupported, TransactionWriter::Invalid => error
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

      # Saving a "never" schedule with a date that has come posts it and removes
      # it, so a repeat of that edit finds it deleted and is answered as Enter
      # Now answers [engineering]. Any other deleted schedule stays a 404.
      def set_scheduled_for_update
        @scheduled = @budget.scheduled_transactions.find_by!(public_id: params[:public_id], account_id: @account.id)
        return unless @scheduled.deleted
        raise ActiveRecord::RecordNotFound unless @scheduled.frequency == "never"

        redirect_to register_path, alert: ScheduledEntry::ALREADY_GONE
      end

      # The form says whether it showed a split (#407), so one loaded before
      # another tab split or unsplit the schedule saves nothing. Without that
      # field: a split takes no amount or category key, even a blank one, and an ordinary schedule
      # needs an amount key, or it would be saved as 0.00.
      def stale_form?
        return true if params.key?(:shown_split) && params[:shown_split].to_s != split?.to_s
        raw = params[:scheduled_transaction]
        sent = ->(*keys) { raw.is_a?(ActionController::Parameters) && keys.any? { |key| raw.key?(key) } }
        split? ? sent.(:outflow, :inflow, :category_id) : !sent.(:outflow, :inflow)
      end

      # The date field shows date_next. Leaving it as shown keeps date_next
      # whatever else changed, and an edit that does not change the frequency
      # keeps date_first too (#427). A frequency-only edit restarts the cadence
      # from the displayed occurrence [reference: enter_now/opt9-opt14, Every
      # other month, Every 3 months ... each counted from the date shown], so
      # date_first follows it, except that the schedule's own day survives:
      # when the displayed date is not on date_first's day (a Jan 31 schedule
      # now due Feb 28, or a twice-a-month schedule on its 16th) date_first
      # stays, and the next occurrence keeps the month end (#61 D-1,
      # [engineering]; the reference never edited a frequency across a clamped
      # date).
      def untouched_dates?
        @scheduled.present? && @date == @scheduled.date_next
      end

      # A frequency change is a real edit, so an out-of-range date still
      # refuses it; only a save that touches neither date nor frequency
      # skips the range check.
      def frequency_changed?(scheduled) = @form[:frequency] != scheduled.frequency

      # Off-day anchor preservation applies only between month-based cadences
      # (MONTH_STEPS and twiceAMonth), where a day other than date_first's is a
      # clamp or the other slot. A day-based cadence (daily, weekly, ...) moves
      # the day of the month without any anchor, and "never" has no cadence, so
      # those restart from the date shown [engineering, #61 R4].
      def keeps_anchor?(scheduled)
        month_based = ->(frequency) { frequency == "twiceAMonth" || ScheduledTransaction::MONTH_STEPS.key?(frequency) }
        month_based.(scheduled.frequency) && month_based.(@form[:frequency]) && scheduled.date_first.day != scheduled.date_next.day
      end

      def range_exempt?
        untouched_dates? && !frequency_changed?(@scheduled)
      end

      # [engineering] also keeps a crafted date out of the posting and the
      # stepping, which run inside the write transaction.
      def date_in_range?
        @date.between?(Date.current.advance(years: -5), Date.current.advance(years: 5))
      end

      def post_saved!(before, kind)
        ScheduledEntry.new(@budget, history: undo_history).post_saved!(@scheduled, before, kind: kind)
      end

      def register_path
        users_budget_account_transactions_path(@budget.public_id, @account.public_id)
      end

      def render_form(template)
        render template, status: :unprocessable_entity
      end

      def blank_form
        # A date of today or earlier posts at once, so the editor starts tomorrow.
        { date: Date.current.tomorrow.iso8601, frequency: "monthly", payee: "", category_id: "", memo: "", outflow: "", inflow: "" }
      end

      def form_from_params
        raw = params[:scheduled_transaction]
        raw = raw.is_a?(ActionController::Parameters) ? raw.permit(:date, :frequency, :payee, :category_id, :memo, :outflow, :inflow) : ActionController::Parameters.new.permit
        { date: raw[:date].to_s, frequency: raw[:frequency].to_s, payee: raw[:payee].to_s.strip, category_id: raw[:category_id].to_s, memo: raw[:memo].to_s, outflow: raw[:outflow].to_s.strip, inflow: raw[:inflow].to_s.strip }
      end

      def payee_record
        @scheduled if @scheduled&.persisted?
      end

      def form_from_scheduled(scheduled)
        amount = scheduled.amount.to_i
        {
          date: scheduled.date_next.iso8601, frequency: scheduled.frequency, payee: shown_payee(scheduled),
          category_id: scheduled.category&.public_id.to_s, memo: scheduled.memo.to_s,
          outflow: amount.negative? ? plain_money(-amount) : "", inflow: amount.positive? ? plain_money(amount) : ""
        }
      end

      def plain_money(milliunits)
        format("%.2f", milliunits / 1000.0)
      end

      # Field-level errors stay in @field_errors by key; the returned list is
      # for everything else. Nothing is saved while either has an entry.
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
          elsif !date_in_range? && !range_exempt?
            errors << DATE_RANGE
          end
        end
        @amounts = {}
        (split? ? [] : %i[outflow inflow]).each do |key|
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
        errors << "Enter an outflow or an inflow, not both." if !split? && form[:outflow].present? && form[:inflow].present?
        errors << "Choose a frequency from the list." unless ScheduledTransaction::FREQUENCIES.include?(form[:frequency])
        errors << "Choose a category from the list." if !split? && form[:category_id].present? && category_options.none? { |category| category.public_id == form[:category_id] }
        errors << "Payee must be 200 characters or fewer." if form[:payee].length > 200 && !payee_kept?(form)
        errors << "Memo must be 500 characters or fewer." if form[:memo].length > 500
        unless payee_kept?(form)
          payee_errors = transfer_errors(form[:payee])
          payee_errors = [ SPLIT_TRANSFER ] if split? && (payee_errors.any? || transfer_target(form[:payee]))
          errors.concat(payee_errors)
        end
        errors
      end

      # Mirrors the JSON API's save semantics. A failed save rolls the payee
      # creation back with it, so no orphan payee survives a validation error.
      # requires_new is load-bearing: create and update wrap this in an outer
      # transaction (write + Undo step in one commit), and a plain joined
      # transaction would let the Rollback bubble to the outer block, which
      # commits, orphaning the payee and reporting "saved".
      def assign_and_save(scheduled, keep_dates: false)
        ScheduledTransaction.transaction(requires_new: true) do
          # #427: the form shows date_next, so writing it back as date_first
          # would move a Jan 31 schedule to the 28th [engineering].
          scheduled.date_first = @date unless keep_dates && (!frequency_changed?(scheduled) || keeps_anchor?(scheduled))
          scheduled.frequency = @form[:frequency]
          scheduled.amount = @amounts[:inflow].to_i - @amounts[:outflow].to_i unless split?
          scheduled.memo = @form[:memo].presence
          category = category_options.find { |option| option.public_id == @form[:category_id] } if @form[:category_id].present? && !split?
          if payee_kept?(@form)
            check_scheduled_payee!(scheduled.payee, current: scheduled)
            scheduled.category = category if scheduled.transfer_account_id.nil?
          elsif (target = transfer_target(@form[:payee]))
            # API semantics: the payee is the account's transfer payee and the
            # category is replaced (the form disables it).
            scheduled.transfer_account = target
            scheduled.payee = target.transfer_payee
            scheduled.category = nil
          else
            name = @form[:payee]
            payee = scheduled_named_payee(name, current: scheduled)
            unless payee&.transfer_payee?
              scheduled.transfer_account = nil
              payee ||= @budget.payees.create!(name: name) if name.present?
              scheduled.payee = payee
              scheduled.category = category
            end
          end
          scheduled.date_next = @date unless keep_dates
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
        # These steps leave the split lines alone and guard them.
        lines = UndoSnapshot.lines_image(after.keys.map(&:to_i))
        undo_history&.record!(
          kind: kind,
          before: { "tx" => {}, "sub" => {}, "sched" => before, UndoSnapshot::LINES_KEY => lines },
          after: { "tx" => {}, "sub" => {}, "sched" => after, UndoSnapshot::LINES_KEY => lines }
        )
      end

      # Whether the schedule being edited is a split, as first read in this request.
      def split?
        return @split if defined?(@split)

        @split = @scheduled&.persisted? ? @scheduled.split? : false
      end
      helper_method :split?

      def plain_total
        amount = @scheduled.amount.to_i
        format("%s$%.2f", amount.negative? ? "-" : "", amount.abs / 1000.0)
      end
      helper_method :plain_total

      # What the Category field shows for a transfer: the card's payment
      # category (from either side) or "Category not needed".
      def transfer_category_label(target)
        card = [ target, @account ].find(&:credit?)
        card ? "Credit Card Payments: #{card.name}" : "Category not needed"
      end
      helper_method :transfer_category_label

      def category_options
        @category_options ||= begin
          options = PlanOrder.categories(@budget.categories.not_deleted.where(internal: false, payment_account_id: nil)).includes(:category_group).to_a
          inflow = inflow_category_option
          inflow ? ([ inflow ] + options) : options
        end
      end

      # #397 the rule lives in Account#inflow_category_option; a row that already
      # carries the category keeps it as an option so saving another field
      # does not drop it.
      def inflow_category_option
        @inflow_category_option ||= @account.inflow_category_option(keeping: @scheduled&.category)
      end
      helper_method :category_options

      def frequency_options
        ScheduledTransaction::FREQUENCIES.map { |frequency| [ FREQUENCY_LABELS.fetch(frequency), frequency ] }
      end
      helper_method :frequency_options
  end
end
