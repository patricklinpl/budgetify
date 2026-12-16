module Users
  # Account register and the ordinary transaction editor (issue #60, slice 2):
  # list, add, edit and delete. Writes go through TransactionWriter, the same
  # code the API uses. Splits are not in this editor. A transfer or card payment
  # is chosen in the Payee field as "To/From <account>" and needs no category.
  # Every lookup is scoped to the current user's plan; other ids are a 404.
  class TransactionsController < ApplicationController
    layout "app_shell"

    TRANSFER_PREFIX = "To/From ".freeze
    # #62 REG-DATE-01 plus the calendar-year presets seen in the reference View menu.
    # The reference Latest 3 Months preset includes the current calendar month
    # and the two before it. Custom From/To is a separate slice.
    PERIODS = { "all" => "All dates", "this_month" => "This month", "last_month" => "Last month", "latest_three_months" => "Latest 3 Months", "this_year" => "This year", "last_year" => "Last year" }.freeze

    before_action :set_budget
    before_action :set_account
    before_action :refuse_closed_account, only: %i[new create]
    before_action :set_transaction, only: %i[edit update destroy]

    def index
      history = @account.transactions.not_deleted.where(budget: @budget)
      scope = history
      # Reconciled rows are hidden by default; showing them only changes the list (#63 REC-01).
      @show_reconciled = params[:reconciled] == "1"
      @show_flags = params[:flags] != "0"
      @hidden_reconciled = @show_reconciled ? 0 : scope.where(cleared: "reconciled").count
      scope = scope.where.not(cleared: "reconciled") unless @show_reconciled
      scope = apply_register_filters(scope)
      @move_destinations = move_destinations if movable_register_account?(@account)
      @running_balance_available = @account.on_budget? && @account.type == "checking" && !@account.closed?
      @show_running_balance = @running_balance_available && params[:running_balance] == "1"
      @transactions = scope.order(date: :desc, created_at: :desc).includes(:payee, :category)
      if @show_running_balance
        @transactions = @transactions.order(id: :desc)
        @running_balances = posted_running_balances(history, scope)
      end
      # #61 UI slice 1: this account's scheduled rows list above the posted
      # register rows. They change no balance and no activity (SCHED-01), and
      # the search/date filters below do not apply to them.
      @scheduled = @budget.scheduled_transactions.not_deleted.where(account_id: @account.id).order(:date_next, :created_at).includes(:payee, :category, :account, :transfer_account)
      # #60 TX-EMPTY-01 / TX-ADD-ANOTHER-01: a row saved without a category is
      # allowed and flagged for categorization. Transfers, splits, inflows (reference
      # behavior for an uncategorized inflow is unverified) and tracking
      # accounts are not flagged. Engineering placement (register note and row cell);
      # the reference's own placement is not verified.
      @needs_category_count = @account.on_budget? ? @account.transactions.not_deleted.where(budget: @budget, category_id: nil, transfer_account_id: nil).where(amount: ..0).where.missing(:sub_transactions).count : 0
    end

    # #62 REG-02 [reference]: the checking fixture shows a running balance
    # after each posted row. [engineering] Use full posted history even when
    # some rows are hidden. Chronological date, creation time and ID reverse
    # the visible order. A split counts once via its parent row. Scheduled
    # projections and other account types are outside this slice.
    def posted_running_balances(history, visible_scope)
      history_with_balances = history.select(:id,
        Arel.sql("SUM(amount) OVER (ORDER BY date, created_at, id ROWS UNBOUNDED PRECEDING) AS running_milliunits"),
        Arel.sql("SUM(amount) OVER () AS ledger_total"))
      visible = Transaction.from(history_with_balances, :transactions).where(id: visible_scope.select(:id))
      balances = visible.pluck(:id, :running_milliunits, :ledger_total)
      # Do not invent a missing opening balance or show misleading partial history.
      return if balances.first && balances.first.last != @account.balance

      balances.to_h { |id, balance, _total| [ id, balance ] }
    end
    private :posted_running_balances

    # #309 (#62 EXPORT-01 follow-up): export the selected register rows. The
    # ids come from the selection checkboxes; every lookup is scoped to this
    # account and plan, other ids are simply absent. With nothing selected the
    # register reloads with a notice [engineering: the reference capture never
    # shows the bar without a selection].
    EXPORT_LIMIT = 500

    def export_selected
      ids = Array(params[:transaction_ids]).map(&:to_s).reject(&:blank?)
      sched_ids = Array(params[:scheduled_ids]).map(&:to_s)
      if ids.size > EXPORT_LIMIT || sched_ids.size > EXPORT_LIMIT
        return redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), alert: "Select at most #{EXPORT_LIMIT} transactions of each kind to export. Nothing was exported."
      end
      transactions = @account.transactions.not_deleted.where(budget: @budget, public_id: ids).includes(:payee, :category, :transfer_account, sub_transactions: [ :payee, :category, :transfer_account ]).to_a
      scheduled = @budget.scheduled_transactions.not_deleted.where(account_id: @account.id, public_id: sched_ids).includes(:payee, :category, :transfer_account, scheduled_sub_transactions: [ :payee, :category, :transfer_account ]).to_a
      if transactions.empty? && scheduled.empty? && ids.empty? && sched_ids.empty?
        redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), alert: "Select at least one transaction to export."
        return
      end
      if transactions.size != ids.uniq.size || scheduled.size != sched_ids.uniq.size
        return redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), alert: "Some selected transactions could not be found. Nothing was exported."
      end
      export = PlanExport.new(@budget)
      send_data export.selected_register_csv(transactions: transactions, scheduled: scheduled),
                type: "text/csv", disposition: "attachment",
                filename: export.selected_register_filename
    end

    # #62 REG-03 / REG-04 bulk actions on the selected posted rows: Memo, Clear,
    # Duplicate, Delete. [reference] REG-03: Memo changes only the selected
    # parents, Clear moves them to cleared, Duplicate adds another parent (a split
    # copies its lines, so no parent-plus-child double effect); REG-04: Delete
    # removes the selected rows with no extra confirmation.
    # [engineering] No silent truncation or skipping. Everything is checked before
    # the first write, and one refusal refuses the whole action: more than
    # BULK_LIMIT ids, an id that is not a posted row of this account (or a repeated
    # id), a scheduled row, a transfer, a loan or adjustment row, and for Clear and
    # Delete a reconciled row. Writes then run in one database transaction, so the
    # affected count always equals the selected count, and the notice says it.
    # Each row is its own Undo step (the history keeps 50), which is why the limit
    # is small.
    BULK_LIMIT = 25
    # #65 FLAG-01: "flag:<color>" sets a flag on every selected row and "flag:none" is
    # the menu's Clear [reference]. A flag changes no amount, date or category, so it
    # is allowed on a reconciled row like Memo; transfer, loan and adjustment rows
    # stay refused for now [unverified: the reference flagged a transfer row].
    FLAG_OPERATIONS = (Transaction::FLAG_COLORS + [ "none" ]).map { |c| "flag:#{c}" }.freeze
    MOVE_ACCOUNT_TYPES = %w[checking savings cash].freeze
    BULK_OPERATIONS = (%w[memo clear duplicate delete move] + FLAG_OPERATIONS).freeze

    def bulk
      operation = params[:operation].to_s
      return bulk_refuse("Choose Memo, Clear, Flag, Duplicate, Delete or Move.") unless BULK_OPERATIONS.include?(operation)

      ids = Array(params[:transaction_ids]).map(&:to_s).reject(&:blank?)
      return bulk_refuse("Select at least one transaction.") if ids.empty?
      return bulk_refuse("Scheduled transactions can't be changed with these actions yet. Untick them first.") if Array(params[:scheduled_ids]).any?
      return bulk_refuse("Select at most #{BULK_LIMIT} transactions at a time. You selected #{ids.size}.") if ids.size > BULK_LIMIT
      return bulk_refuse("A transaction was selected more than once.") if ids.uniq.size != ids.size

      rows = @account.transactions.not_deleted.where(budget: @budget, public_id: ids).includes(:payee, :category, sub_transactions: [ :payee, :category ]).to_a
      return bulk_refuse("#{ids.size - rows.size} of the #{ids.size} selected transactions could not be found. Nothing was changed.") if rows.size != ids.size

      problem = bulk_problem(rows, operation)
      return bulk_refuse("#{problem} Nothing was changed.") if problem

      memo = params[:memo].to_s.strip
      return bulk_refuse("A memo can be at most 200 characters. Nothing was changed.") if operation == "memo" && memo.size > 200

      if operation == "move"
        return bulk_refuse("Select one ordinary transaction to move.") unless rows.one? && movable_register_account?(@account)

        destination = move_destinations.find_by(public_id: params[:destination_account_id].presence)
        return bulk_refuse("Choose another open cash, checking or savings account in this plan.") unless destination
      end

      begin
        Transaction.transaction { rows.each { |row| bulk_apply(row, operation, memo, destination: destination) } }
      rescue TransactionWriter::Invalid => e
        return bulk_refuse("#{e.message} Nothing was changed.")
      end
      announce_undo_notice
      verb = { "memo" => "updated", "clear" => "cleared", "duplicate" => "duplicated", "delete" => "deleted", "move" => "moved" }.fetch(operation) { operation == "flag:none" ? "unflagged" : "flagged" }
      redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), notice: "#{rows.size} #{"transaction".pluralize(rows.size)} #{verb}."
    end

    # #62 REG-01 / REG-DATE-01. The GET form applies on Enter or Search,
    # never while typing. [reference, register/search/by_memo and by_category]
    # Memo and category can also match posted rows. [engineering] Treat the
    # entire query as a literal case-insensitive substring; combined predicates,
    # amount parsing and split-child searches are outside this slice. The filter
    # changes what's listed but not balances, data, or reconciled visibility.
    def apply_register_filters(scope)
      @search = params[:q].to_s.strip.first(200)
      @period = PERIODS.key?(params[:period]) ? params[:period] : "all"
      before = scope.count
      range = period_range(@period)
      scope = scope.where(date: range) if range
      if @search.present?
        pattern = "%#{ActiveRecord::Base.sanitize_sql_like(@search.downcase)}%"
        payees = @budget.payees.where("lower(payees.name) LIKE ? ESCAPE '\\'", pattern).select(:id)
        categories = @budget.categories.not_deleted.where("lower(categories.name) LIKE ? ESCAPE '\\'", pattern).select(:id)
        # #65 FLAG-01 [reference]: the search also matched a flagged row by its flag name
        # and by its color name, and a non-matching color hid it.
        flagged = Transaction::FLAG_COLORS.select { |c| c.include?(@search.downcase) || @budget.flag_label(c).downcase.include?(@search.downcase) }
        table = Transaction.arel_table
        matching = table[:payee_id].in(payees.arel).or(table[:flag_color].in(flagged)).or(table[:flag_name].lower.matches(pattern, "\\"))
        scope = scope.where(matching.or(table[:memo].lower.matches(pattern, "\\")).or(table[:category_id].in(categories.arel)))
      end
      @hidden_by_filters = before - scope.count
      @filtered = @search.present? || range.present?
      scope
    end
    private :apply_register_filters

    def period_range(period)
      today = Date.current
      case period
      when "this_month" then today.beginning_of_month..today.end_of_month
      when "last_month" then (today.beginning_of_month - 1.month)..(today.beginning_of_month - 1.day)
      when "latest_three_months" then (today.beginning_of_month - 2.months)..today.end_of_month
      when "this_year" then today.beginning_of_year..today.end_of_year
      when "last_year" then (today.beginning_of_year - 1.year)..(today.beginning_of_year - 1.day)
      end
    end
    private :period_range

    def new
      @form = blank_form(date: params[:date])
      @errors = []
      @field_errors = {}
    end

    def create
      @form = form_from_params
      restore_category_choice
      @errors = validate(@form)
      return render_form(:new) if @errors.any? || @field_errors.any?
      return create_scheduled(future_date) if future_date

      begin
        Transaction.transaction { @saved = writer.persist_new!(writer.build(attributes_for(@form).merge("account_id" => @account.public_id))) }
      rescue TransactionWriter::Invalid => e
        @errors = [ e.message ]
        @field_errors = {}
        return render_form(:new)
      end

      announce_undo_notice
      redirect_after_create("Transaction saved.")
    end

    def edit
      @form = form_from_transaction(@transaction)
      @errors = []
      @field_errors = {}
    end

    def update
      @form = form_from_params
      @errors = validate(@form)
      return render_form(:edit) if @errors.any? || @field_errors.any?

      # Saving a reconciled row can put the reconciliation out of balance (the
      # reference asks first). Reference checks: a memo-only edit saves without
      # the warning; an amount edit asks. Date, payee and category were not
      # checked, so they keep asking. The first Save writes nothing and shows the
      # warning with the typed values; Cancel on the warning keeps the editor
      # and the values; Save on the warning writes. Status stays reconciled.
      if @transaction.cleared == "reconciled" && params[:confirm_reconciled] != "1" && balance_field_changed?
        @reconciled_warning = params[:confirm_reconciled] != "0"
        return render :edit, status: :unprocessable_entity
      end

      begin
        Transaction.transaction do
          attrs = attributes_for(@form).merge(unexposed_attributes)
          replacing, side_rows = revised_loan_side_rows(attrs)
          writer.update!(@transaction, attrs, rebuild_subs: false, extra_rows: side_rows, replacing: replacing)
        end
      rescue TransactionWriter::Invalid => e
        @errors = [ e.message ]
        @field_errors = {}
        return render_form(:edit)
      end
      announce_undo_notice
      redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), notice: "Transaction saved."
    end

    def destroy
      if @transaction.cleared == "reconciled" && params[:confirm_reconciled] != "1"
        return render :confirm_delete, status: :unprocessable_entity
      end

      # [reference, captured 2026-12-02] deleting a loan payment from the source
      # register also removes its estimated-interest and escrow lines.
      begin
        Transaction.transaction { writer.destroy!(@transaction, replacing: loan_side_rows(@transaction)) }
      rescue TransactionWriter::Invalid => e
        # e.g. the other side of a split transfer (#60), which only its split can delete.
        return redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), alert: e.message
      end
      announce_undo_notice
      redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), notice: "Transaction deleted."
    end

    private
      def redirect_after_create(notice)
        if params[:commit_action] == "another"
          redirect_to new_users_budget_account_transaction_path(@budget.public_id, @account.public_id, date: @form[:date]), notice: notice
        else
          redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), notice: notice
        end
      end

      # The typed date when it is after today, else nil. A bad date is left to
      # the writer's message.
      def future_date
        date = valid_date_text(@form[:date])
        Date.iso8601(date) if date && Date.iso8601(date) > Date.current
      end

      # #406 [reference: transactions/add/future_dated.json]: a new row dated
      # after today is saved as a one-time schedule, so no balance, activity or
      # Ready to Assign moves until it posts. Only this form does it: an edit
      # and the v1 API still refuse a future date. The writer resolves payee,
      # category and transfer exactly as for a posted row; its row is not saved.
      # [engineering] submission_id is the form's one-time id and becomes the
      # schedule's public id, so the same form posted twice saves one schedule.
      def create_scheduled(date)
        ScheduledTransaction.transaction do
          id = submission_id
          unless id && @budget.scheduled_transactions.exists?(public_id: id)
            row = TransactionWriter.new(@budget).assign(@budget.transactions.new(account: @account), attributes_for(@form).except("date"))
            scheduled = @budget.scheduled_transactions.create!(
              public_id: id, account: @account, date_first: date, date_next: date, frequency: "never",
              amount: row.amount.to_i, payee: row.payee, category: row.category, transfer_account: row.transfer_account,
              memo: row.memo.presence, flag_color: row.flag_color
            )
            image = scheduled.attributes.slice(*UndoSnapshot::SCHED_FIELDS).as_json
            undo_history&.record!(
              kind: :create_scheduled,
              before: { "tx" => {}, "sub" => {}, "sched" => { scheduled.id.to_s => image.merge("deleted" => true) } },
              after: { "tx" => {}, "sub" => {}, "sched" => { scheduled.id.to_s => image } }
            )
          end
        end
        announce_undo_notice
        redirect_after_create("Transaction saved under Scheduled Transactions.")
      rescue TransactionWriter::Invalid, ActiveRecord::RecordInvalid => e
        @errors = [ e.is_a?(ActiveRecord::RecordInvalid) ? e.record.errors.full_messages.to_sentence : e.message ]
        @field_errors = {}
        render_form(:new)
      end

      def submission_id
        id = params[:submission_id].to_s
        # Scoped to the plan, so a sent id can never name another plan's schedule.
        Digest::UUID.uuid_v5(Digest::UUID::OID_NAMESPACE, "#{@budget.id}/#{id}") if id.present?
      end

      def bulk_refuse(message)
        redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), alert: message
      end

      # The first reason the selection cannot take this action, or nil.
      def bulk_problem(rows, operation)
        count = ->(list) { "#{list.size} selected #{"transaction".pluralize(list.size)}" }
        special = rows.select { |r| r.transfer_account_id.present? || r.loan_kind.present? || r.balance_adjustment? || payment_loan(r) }
        return "#{count.(special)} #{special.size == 1 ? "is" : "are"} a transfer, payment or loan row, which these actions don't cover yet." if special.any?

        if operation == "move" && rows.any? { |row| row.opening_balance? || row.import_id.present? || row.matched_transaction_id.present? || row.sub_transactions.any? { |sub| !sub.deleted? } }
          return "Move supports ordinary posted transactions only, not starting balances, imported, matched or split rows."
        end

        if %w[clear delete move].include?(operation)
          reconciled = rows.select { |r| r.cleared == "reconciled" }
          return "#{count.(reconciled)} #{reconciled.size == 1 ? "is" : "are"} reconciled." if reconciled.any?
        end
        nil
      end

      def movable_register_account?(account)
        account.on_budget? && !account.closed? && MOVE_ACCOUNT_TYPES.include?(account.type)
      end

      def move_destinations
        @budget.accounts.not_deleted.where(closed: false, on_budget: true, type: MOVE_ACCOUNT_TYPES).where.not(id: @account.id).order(:name, :id)
      end

      def bulk_apply(row, operation, memo, destination:)
        case operation
        when "memo"
          writer.update!(row, bulk_attributes(row).merge("memo" => memo), rebuild_subs: false)
        when "clear"
          writer.update!(row, bulk_attributes(row).merge("cleared" => "cleared"), rebuild_subs: false)
        when "duplicate"
          attrs = bulk_attributes(row).merge("account_id" => @account.public_id, "cleared" => "uncleared")
          attrs["subtransactions"] = row.sub_transactions.reject(&:deleted).map { |sub| { "amount" => sub.amount, "memo" => sub.memo, "payee_id" => sub.payee&.public_id, "category_id" => sub.category&.public_id }.compact } if row.sub_transactions.any?
          writer.persist_new!(writer.build(attrs))
        when "delete"
          writer.destroy!(row)
        when "move"
          writer.update!(row, bulk_attributes(row), rebuild_subs: false, move_to_account: destination)
        when /\Aflag:(\w+)\z/
          color = $1 == "none" ? nil : $1
          writer.update!(row, bulk_attributes(row).except("flag_color", "flag_name").merge("flag_color" => color), rebuild_subs: false)
        end
      end

      # Every saved field is passed back so an update changes only what the
      # action names (the writer clears flag and category when they are absent).
      def bulk_attributes(row)
        { "date" => row.date.iso8601, "amount" => row.amount.to_i, "memo" => row.memo, "payee_id" => row.payee&.public_id,
          "category_id" => row.category&.public_id, "flag_color" => row.flag_color, "flag_name" => row.flag_name }.compact
      end

      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end

      def set_account
        @account = @budget.accounts.not_deleted.find_by!(public_id: params[:account_public_id])
      end

      # The register hides Add Transaction on a closed account; this keeps a direct
      # visit or POST from adding anyway. Editing or deleting an existing row stays open.
      # [reference: the closed-account register's add control is disabled; refusing server-side is engineering]
      def refuse_closed_account
        redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), alert: "A closed account can't take new transactions." if @account.closed?
      end

      def set_transaction
        @transaction = @budget.transactions.not_deleted.find_by!(public_id: params[:public_id], account_id: @account.id)
        # A balance adjustment is edited and deleted only through its own
        # editor (#66 LOAN-08 item 8) [reference, captured 2026-12-02: the
        # adjustment row opens the Edit Balance Adjustment dialog].
        if @transaction.balance_adjustment?
          return head :not_found if action_name == "destroy"

          return redirect_to edit_users_budget_account_balance_adjustment_path(@budget.public_id, @account.public_id, @transaction.public_id)
        end
        # A loan charge is edited and deleted only through its own editor
        # (#66): the ordinary form would let the sign and payee drift from the
        # loan ledger.
        if @transaction.loan_kind.present?
          return head :not_found if action_name == "destroy"

          return redirect_to edit_users_budget_account_loan_charge_path(@budget.public_id, @account.public_id, @transaction.public_id)
        end
        # A payment row on a loan register is edited and deleted only through
        # the loan's Edit Payment editor (#66 LOAN-08), which writes the
        # source row so the payment pair stays in sync.
        if @account.loan? && @transaction.transfer_account_id.present? && @transaction.transfer_transaction_id.present?
          return head :not_found if action_name == "destroy"

          return redirect_to edit_users_budget_account_loan_payment_path(@budget.public_id, @account.public_id, @transaction.public_id)
        end

        # A split opens its own editor; saving here would drop it. A linked transfer is edited here
        # through the writer, which keeps the other side in step.
        return unless @transaction.sub_transactions.exists? && action_name != "destroy"

        redirect_to edit_users_budget_account_transaction_split_path(@budget.public_id, @account.public_id, @transaction.public_id)
      end

      def writer
        @writer ||= TransactionWriter.new(@budget, history: undo_history)
      end

      def render_form(template)
        render template, status: :unprocessable_entity
      end

      def blank_form(date: nil)
        { date: valid_date_text(date) || Date.current.iso8601, payee: "", category_id: "", memo: "", outflow: "", inflow: "" }
      end

      def valid_date_text(text)
        Date.iso8601(text.to_s).iso8601
      rescue ArgumentError, TypeError
        nil
      end

      def form_from_params
        raw = params[:transaction]
        raw = raw.is_a?(ActionController::Parameters) ? raw.permit(:date, :payee, :category_id, :memo, :outflow, :inflow) : ActionController::Parameters.new.permit
        { date: raw[:date].to_s, payee: raw[:payee].to_s.strip, category_id: raw[:category_id].to_s, memo: raw[:memo].to_s, outflow: raw[:outflow].to_s.strip, inflow: raw[:inflow].to_s.strip }
      end

      # The marker is UI provenance, not permission to write a category. For an
      # automatic selection, re-check the current payee/category pair before Save.
      # Ordinary category validation still applies to every submitted category.
      def restore_category_choice
        raw = params[:transaction]
        choice = raw[:category_choice] if raw.is_a?(ActionController::Parameters)
        @category_choice = choice if %w[manual suggested].include?(choice)
        return unless @category_choice == "suggested"

        return if current_suggestion?

        @form[:category_id] = ""
        @category_choice = nil
      end

      # On POST, check only this payee. The two ranked lookups are for rendering
      # the suggestions for all payees, not for validating a single selection.
      def current_suggestion?
        name = @form[:payee].downcase
        return false if name.start_with?(TRANSFER_PREFIX.downcase)

        category = category_options.find { |option| option.public_id == @form[:category_id] && !option.hidden? }
        return false unless category

        payee_id = payees_with_category_suggestions.where("LOWER(name) = ?", name).pick(:id)
        return false unless payee_id

        history = payee_category_history.where(payee_id: payee_id).order(date: :desc, created_at: :desc, id: :desc)
        history.pick(:category_id) == category.id && history.where(account_id: @account.id).pick(:category_id) == category.id
      end

      # False only for a memo-only edit. Every other field keeps the warning.
      def balance_field_changed?
        stored = form_from_transaction(@transaction)
        return true if %i[date payee category_id].any? { |key| @form[key] != stored[key] }

        @amounts[:inflow].to_i - @amounts[:outflow].to_i != @transaction.amount.to_i
      end

      # The loan a payment row transfers into, when the row is a loan payment.
      def payment_loan(transaction)
        loan = transaction.transfer_account
        loan if loan&.loan? && transaction.account_id != loan.id
      end

      def loan_side_rows(transaction)
        loan = payment_loan(transaction)
        loan ? loan.loan_payment_side_rows_for(transaction).to_a : []
      end

      # [engineering] editing a loan payment from its source register re-derives
      # the estimated-interest and escrow lines exactly as the loan's Edit Payment
      # does (the values only move when the amount falls below interest plus
      # escrow or the date moves months). Moving the payment to another loan drops the
      # old loan's lines and derives the new loan's; moving it off loans drops them.
      def revised_loan_side_rows(attrs)
        loan = payment_loan(@transaction)
        return [ [], [] ] unless loan

        return loan.revised_loan_payment_side_rows(@transaction, -attrs["amount"].to_i, Date.iso8601(attrs["date"])) if attrs["transfer_account_id"] == loan.public_id

        # Moved to another loan: the old loan's lines go and the new loan derives
        # its own for this amount and date. Moved off loans: they just go.
        target = @budget.accounts.not_deleted.find_by(public_id: attrs["transfer_account_id"]) if attrs["transfer_account_id"].present?
        return [ loan_side_rows(@transaction), [] ] unless target&.loan?

        [ loan_side_rows(@transaction), target.revised_loan_payment_side_rows(@transaction, -attrs["amount"].to_i, Date.iso8601(attrs["date"])).last ]
      end

      # The other side of a reconciled transfer when it is reconciled too: the
      # reference dialogs name it. [engineering] a reconciled transfer whose other
      # side is not reconciled keeps the plain transaction wording (uncaptured).
      def reconciled_counterpart
        return unless @transaction&.cleared == "reconciled"

        other = @transaction.transfer_transaction
        other.account if other && !other.deleted? && other.cleared == "reconciled"
      end
      helper_method :reconciled_counterpart

      # The split row this transaction is the counterpart of (#60), or nil.
      def split_transfer_source
        return if @transaction&.id.nil?

        @split_transfer_source ||= SubTransaction.not_deleted.find_by(transfer_transaction_id: @transaction.id)
      end
      helper_method :split_transfer_source

      def stored_form
        form_from_transaction(@transaction)
      end
      helper_method :stored_form

      def form_from_transaction(transaction)
        amount = transaction.amount.to_i
        {
          date: transaction.date.iso8601, payee: transaction.transfer_account ? "#{TRANSFER_PREFIX}#{transaction.transfer_account.name}" : transaction.payee&.name.to_s, category_id: transaction.category&.public_id.to_s, memo: transaction.memo.to_s,
          outflow: amount.negative? ? plain_money(-amount) : "", inflow: amount.positive? ? plain_money(amount) : ""
        }
      end

      def plain_money(milliunits)
        format("%.2f", milliunits / 1000.0)
      end

      # Field-level errors are kept in @field_errors by key; the returned list
      # is for everything else. Nothing is saved while either has an entry.
      def validate(form)
        @field_errors = {}
        errors = []
        errors << "Enter a date." if form[:date].blank?
        errors << "The date must be no more than five years ahead." if action_name == "create" && future_date && future_date > Date.current.advance(years: 5)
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
        errors << "Choose a category from the list." if form[:category_id].present? && category_options.none? { |category| category.public_id == form[:category_id] }
        errors << "Payee must be 200 characters or fewer." if form[:payee].length > 200
        if form[:payee].downcase.start_with?(TRANSFER_PREFIX.downcase)
          matches = transfer_matches(form)
          errors << "There is no other open account with that name. Choose a To/From entry from the list." if matches.empty?
          errors << "More than one open account has that name, so the transfer would be ambiguous. Rename one of the accounts first." if matches.size > 1
        end
        errors
      end

      def attributes_for(form)
        outflow = @amounts[:outflow].to_i
        inflow = @amounts[:inflow].to_i
        {
          "date" => form[:date], "amount" => inflow - outflow, "memo" => form[:memo], "payee_name" => form[:payee].presence,
          "category_id" => form[:category_id].presence
        }.tap do |attributes|
          if (target = transfer_target(form))
            # The category is replaced, as in the reference: a card payment uses
            # the card's Credit Card Payments category, other transfers need none.
            attributes["transfer_account_id"] = target.public_id
            # [reference, captured 2026-12-01] a payment to a loan keeps the loan's paired category.
            attributes["category_id"] = target.loan? ? target.paired_category&.public_id : nil
            attributes.delete("payee_name")
          end
          # Editing: an emptied payee or category clears it.
          attributes["payee_id"] = nil if form[:payee].blank?
          attributes.delete("payee_name") if form[:payee].blank?
          # A transfer's Category select is disabled, so it posts blank; that must not
          # clear the paired category a loan payment keeps.
          attributes["category_id"] = nil if form[:category_id].blank? && !(target&.loan?)
        end
      end

      # The editor has no flag fields. The writer assigns flags unconditionally
      # (API semantics), so an edit here passes the stored values back to keep
      # them instead of clearing them.
      def unexposed_attributes
        { "flag_color" => @transaction.flag_color, "flag_name" => @transaction.flag_name }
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
        current = @transaction&.transfer_account
        matches = [ current ] if matches.empty? && current && current.name.downcase == wanted
        matches
      end

      # What the Category field shows for a transfer: the card's payment
      # category (from either side) or "Category not needed".
      def transfer_category_label(target)
        card = [ target, @account ].find(&:credit?)
        return "Credit Card Payments: #{card.name}" if card
        paired = target.loan? && @account.id != target.id ? target.paired_category : nil
        paired ? "#{paired.category_group.name}: #{paired.name}" : "Category not needed"
      end
      helper_method :transfer_category_label

      def payees_with_category_suggestions
        @budget.payees.not_deleted.where(transfer_account_id: nil, hidden: false, manual_category_suggestions: true)
      end

      def payee_category_history
        @budget.transactions.not_deleted.where(transfer_account_id: nil, loan_kind: nil, opening_balance: false)
               .where.not(payee_id: nil)
      end

      def last_category_by_payee(scope)
        ranked = scope.select(:payee_id, :category_id,
          Arel.sql("ROW_NUMBER() OVER (PARTITION BY payee_id ORDER BY date DESC, created_at DESC, id DESC) AS usage_rank"))
        Transaction.from(ranked, :transactions).where(usage_rank: 1).pluck(:payee_id, :category_id).to_h
      end

      def transfer_accounts
        # Only open accounts can receive a transfer; closed ones are not offered.
        @transfer_accounts ||= @budget.accounts.not_deleted.where(closed: false).where.not(id: @account.id).order(:name).to_a
      end
      helper_method :transfer_accounts

      def category_options
        @category_options ||= begin
          options = @budget.categories.not_deleted.where(internal: false, payment_account_id: nil).order(:name).to_a
          inflow = inflow_category_option
          inflow ? ([ inflow ] + options) : options
        end
      end

      # #397 the rule lives in Account#inflow_category_option; a row that already
      # carries the category keeps it as an option so saving another field
      # does not drop it.
      def inflow_category_option
        @inflow_category_option ||= @account.inflow_category_option(keeping: @transaction&.category)
      end
      helper_method :category_options

      # #60 TX-01 [reference, captured 2026-12-15]: picking an existing payee in
      # Add Transaction fills Category with that payee's last-used category.
      # Only the unambiguous case is offered: when this account's last category
      # for the payee and the plan-wide last category disagree, the payee is
      # left out (the reference's rule there is unverified, fixture
      # transactions/payee/autofill_existing_payee.json). Hidden/deleted
      # categories are never filled.
      def payee_last_categories
        @payee_last_categories ||= begin
          base = payee_category_history
          plan_last = last_category_by_payee(base)
          account_last = last_category_by_payee(base.where(account_id: @account.id))
          options_by_id = category_options.index_by(&:id)
          payees_with_category_suggestions.filter_map do |payee|
            plan_category_id = plan_last[payee.id]
            next unless plan_category_id
            account_category_id = account_last[payee.id]
            next unless account_category_id == plan_category_id
            category = options_by_id[plan_category_id]
            [ payee.name.downcase, category.public_id ] if category && !category.hidden?
          end.to_h
        end
      end
      helper_method :payee_last_categories
  end
end
