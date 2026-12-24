module Users
  # Account register and the ordinary transaction editor (issue #60, slice 2):
  # list, add, edit and delete. Writes go through TransactionWriter, the same
  # code the API uses. Splits are not in this editor. A transfer or card payment
  # is chosen in the Payee field as "To/From <account>" and needs no category.
  # Every lookup is scoped to the current user's plan; other ids are a 404.
  class TransactionsController < ApplicationController
    include TransferPayeeText

    layout "app_shell"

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
      @transactions = scope.order(date: :desc, created_at: :desc).includes(:payee, :category, :transfer_account)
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
    # The whole action is one Undo step (#416); the limit keeps one request small.
    BULK_LIMIT = 25
    # #65 FLAG-01: "flag:<color>" sets a flag on every selected row and "flag:none" is
    # the menu's Clear [reference]. A flag changes no amount, date or category, so it
    # is allowed on a reconciled row like Memo and on a posted cash transfer.
    # [engineering] Only the selected leg changes. The reference did not inspect its pair.
    FLAG_OPERATIONS = (Transaction::FLAG_COLORS + [ "none" ]).map { |c| "flag:#{c}" }.freeze
    MOVE_ACCOUNT_TYPES = %w[checking savings cash].freeze
    # #415 review actions on imported rows. They have their own rules (bulk_review).
    REVIEW_OPERATIONS = %w[approve reject match unmatch].freeze
    BULK_OPERATIONS = (%w[memo clear duplicate delete move categorize] + REVIEW_OPERATIONS + FLAG_OPERATIONS).freeze

    def bulk
      operation = params[:operation].to_s
      return bulk_refuse("Choose Memo, Clear, Flag, Categorize, Duplicate, Delete, Move, Approve, Reject, Match or Unmatch.") unless BULK_OPERATIONS.include?(operation)

      ids = Array(params[:transaction_ids]).map(&:to_s).reject(&:blank?)
      return bulk_refuse("Select at least one transaction.") if ids.empty?
      return bulk_refuse("Scheduled transactions can't be changed with these actions yet. Untick them first.") if Array(params[:scheduled_ids]).any?
      return bulk_refuse("Select at most #{BULK_LIMIT} transactions at a time. You selected #{ids.size}.") if ids.size > BULK_LIMIT
      return bulk_refuse("A transaction was selected more than once.") if ids.uniq.size != ids.size

      rows = @account.transactions.not_deleted.where(budget: @budget, public_id: ids).includes(:payee, :category, sub_transactions: [ :payee, :category ]).to_a
      return bulk_refuse("#{ids.size - rows.size} of the #{ids.size} selected transactions could not be found. Nothing was changed.") if rows.size != ids.size

      return bulk_review(operation, ids, rows) if REVIEW_OPERATIONS.include?(operation)

      problem = bulk_problem(rows, operation)
      return bulk_refuse("#{problem} Nothing was changed.") if problem

      if operation == "categorize"
        category, problem = bulk_category(rows)
        return bulk_refuse("#{problem} Nothing was changed.") if problem
      end

      memo = params[:memo].to_s.strip
      return bulk_refuse("A memo can be at most 200 characters. Nothing was changed.") if operation == "memo" && memo.size > 200

      if operation == "move"
        return bulk_refuse("Select one ordinary transaction to move.") unless rows.one? && movable_register_account?(@account)

        destination = move_destinations.find_by(public_id: params[:destination_account_id].presence)
        return bulk_refuse("Choose another open cash, checking or savings account in this plan.") unless destination
      end

      unchanged = 0
      begin
        Transaction.transaction do
          # [engineering] The selected rows are read again first, past the query
          # cache, so a change another request made since the lookup is not
          # written back; the checks run on these rows.
          rows = operation == "duplicate" ? bulk_reread(ids, explain_deleted: true) : bulk_reread(ids)
          problem = bulk_problem(rows, operation)
          raise TransactionWriter::Invalid, problem if problem

          if operation == "categorize"
            category, problem = bulk_category(rows)
            raise TransactionWriter::Invalid, problem if problem

            unchanged = rows.count { |row| row.category_id == category.id }
          end
          # #416 [engineering] one Undo step for the whole action; Move is one row and keeps its own.
          apply = -> { rows.each { |row| bulk_apply(row, operation, memo, destination: destination, category: category) } }
          operation == "move" ? apply.call : writer.group!(bulk_step_kind(operation), rows, &apply)
        end
      rescue TransactionWriter::Invalid => e
        return bulk_refuse("#{e.message} Nothing was changed.")
      end
      announce_undo_notice
      return redirect_to(users_budget_account_transactions_path(@budget.public_id, @account.public_id), notice: bulk_categorize_notice(rows.size, unchanged, category)) if operation == "categorize"

      verb = { "memo" => "updated", "clear" => "cleared", "duplicate" => "duplicated", "delete" => "deleted", "move" => "moved" }.fetch(operation) { operation == "flag:none" ? "unflagged" : "flagged" }
      redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), notice: "#{rows.size} #{"transaction".pluralize(rows.size)} #{verb}."
    end

    # #62 REG-01 / REG-DATE-01. The GET form applies on Enter or Search,
    # never while typing. [reference, register/search/by_memo and by_category]
    # Memo and category can also match posted rows. [engineering] Treat the
    # entire query as a literal case-insensitive substring; combined predicates
    # are outside this slice. #416 [reference, register/search/by_amount]: a query
    # that is one amount in the plan's number format also matches the amount (see
    # RegisterAmountSearch), on the row or on one of a split's live lines, alongside
    # the text match. The filter changes what's listed but not balances, data, or
    # reconciled visibility.
    def apply_register_filters(scope)
      @search = params[:q].to_s.delete("\u0000").strip.first(200)
      @period = PERIODS.key?(params[:period]) ? params[:period] : "all"
      before = scope.count
      @period_range = period_range(@period)
      scope = scope.where(date: @period_range) if @period_range
      if @search.present?
        pattern = "%#{ActiveRecord::Base.sanitize_sql_like(@search.downcase)}%"
        # #459 names are matched by NameCheck.key, as SQLite's lower() only folds ASCII.
        name_pattern = "%#{ActiveRecord::Base.sanitize_sql_like(NameCheck.key(@search))}%"
        payees = @budget.payees.where("name_key(payees.name) LIKE ? ESCAPE '\\'", name_pattern).select(:id)
        categories = @budget.categories.not_deleted.where("name_key(categories.name) LIKE ? ESCAPE '\\'", name_pattern).select(:id)
        # #65 FLAG-01 [reference]: the search also matched a flagged row by its flag name
        # and by its color name, and a non-matching color hid it.
        flagged = Transaction::FLAG_COLORS.select { |c| c.include?(@search.downcase) || @budget.flag_label(c).downcase.include?(@search.downcase) }
        table = Transaction.arel_table
        matching = table[:payee_id].in(payees.arel).or(table[:flag_color].in(flagged)).or(table[:flag_name].lower.matches(pattern, "\\"))
        # #402 [engineering] a loan payment is listed as "Payment: <loan>", which is not its stored payee name.
        loans = @budget.accounts.not_deleted.where(type: Account::LOAN_TYPES).select { |a| payment_target?(a) && transfer_label(a).downcase.include?(@search.downcase) }
        matching = matching.or(table[:transfer_account_id].in(loans.map(&:id))) if loans.any?
        if (card_payments = register_card_payment_search_ids)
          matching = matching.or(table[:id].in(card_payments.arel))
        end
        matching = matching.or(table[:memo].lower.matches(pattern, "\\")).or(table[:category_id].in(categories.arel))
        if (amount = RegisterAmountSearch.parse(@search, @budget.currency_format))
          lines = SubTransaction.not_deleted.where(transaction_id: @account.transactions.select(:id)).where(amount.condition(SubTransaction.arel_table[:amount])).select(:transaction_id)
          matching = matching.or(amount.condition(table[:amount])).or(table[:id].in(lines.arel))
        end
        scope = scope.where(matching)
      end
      @hidden_by_filters = before - scope.count
      @filtered = @search.present? || @period_range.present?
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
      redirect_after_create(notice: "Transaction saved.")
    end

    def edit
      @form = form_from_transaction(@transaction)
      @errors = []
      @field_errors = {}
    end

    def update
      @form = form_from_params
      return stale_edit_response if stale_edit?

      @errors = validate(@form)
      return render_form(:edit) if @errors.any? || @field_errors.any?

      # Saving a reconciled row can put the reconciliation out of balance (the
      # reference asks first). Reference checks: a memo-only edit saves without
      # the warning; an amount edit asks. Date, payee and category were not
      # checked, so they keep asking. The first Save writes nothing and shows the
      # warning with the typed values; Cancel on the warning keeps the editor
      # and the values; Save on the warning writes. Status stays reconciled.
      changes_reconciled_row = @transaction.cleared == "reconciled" && balance_field_changed?
      confirmed_reconciled_transfer = changes_reconciled_row && params[:confirm_reconciled] == "1"
      if changes_reconciled_row && !confirmed_reconciled_transfer
        @reconciled_warning = params[:confirm_reconciled] != "0"
        return render :edit, status: :unprocessable_entity
      end

      begin
        Transaction.transaction do
          # Checked again inside the write transaction (SQLite takes the write
          # lock first), so no other save can land between the check and the write.
          raise StaleEdit if stale_edit?(reload: true)

          writer.update!(@transaction, attributes_for(@form).merge(unexposed_attributes), rebuild_subs: false,
            confirmed_reconciled_transfer: confirmed_reconciled_transfer)
        end
      rescue StaleEdit
        return stale_edit_response
      rescue TransactionWriter::Invalid => e
        @errors = [ e.message ]
        @field_errors = {}
        return render_form(:edit)
      end
      announce_undo_notice
      redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), notice: "Transaction saved."
    end

    # [engineering, #60 audit] The editor saves the whole form, so a tab opened
    # before another tab changed the amount, the other account or the memo would
    # silently put the old values back on both legs. The form carries a
    # fingerprint of what it was opened on (this row and, for a transfer, the
    # other leg). A save whose fingerprint no longer matches writes nothing and
    # shows what the transaction reads now. A form without the field (an older
    # page) is not checked.
    class StaleEdit < StandardError; end

    def destroy
      if @transaction.cleared == "reconciled" && params[:confirm_reconciled] != "1"
        return render :confirm_delete, status: :unprocessable_entity
      end

      # [reference, captured 2026-12-02] deleting a loan payment from the source
      # register also removes its estimated-interest and escrow lines; the
      # writer does that.
      begin
        Transaction.transaction { writer.destroy!(@transaction) }
      rescue TransactionWriter::Invalid => e
        # e.g. the other side of a split transfer (#60), which only its split can delete.
        return redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), alert: e.message
      end
      announce_undo_notice
      redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), notice: "Transaction deleted."
    end

    private
      def redirect_after_create(flash_message)
        if params[:commit_action] == "another"
          redirect_to new_users_budget_account_transaction_path(@budget.public_id, @account.public_id, date: @form[:date]), flash_message
        else
          redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), flash_message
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
      def create_scheduled(date)
        notice = "Transaction saved under Scheduled Transactions."
        submission = ScheduleSubmission.new(@budget, @account, params[:submission_id], **@form.slice(:payee, :category_id, :memo), frequency: "never", date: date, amounts: @amounts)
        repeated = nil
        ScheduledTransaction.transaction do
          unless (repeated = submission.repeat_flash(notice))
            row = TransactionWriter.new(@budget).assign(@budget.transactions.new(account: @account), attributes_for(@form).except("date"))
            scheduled = @budget.scheduled_transactions.create!(
              public_id: submission.public_id, account: @account, date_first: date, date_next: date, frequency: "never",
              amount: row.amount.to_i, payee: row.payee, category: row.category, transfer_account: row.transfer_account,
              memo: row.memo.presence, flag_color: row.flag_color
            )
            image = scheduled.attributes.slice(*UndoSnapshot::SCHED_FIELDS).as_json
            undo_history&.record!(
              kind: :create_scheduled,
              before: { "tx" => {}, "sub" => {}, "sched" => { scheduled.id.to_s => image.merge("deleted" => true) }, UndoSnapshot::LINES_KEY => { scheduled.id.to_s => {} } },
              after: { "tx" => {}, "sub" => {}, "sched" => { scheduled.id.to_s => image }, UndoSnapshot::LINES_KEY => { scheduled.id.to_s => {} } }
            )
          end
        end
        announce_undo_notice
        redirect_after_create(repeated || { notice: notice })
      rescue TransactionWriter::Invalid, ActiveRecord::RecordInvalid => e
        @errors = [ e.is_a?(ActiveRecord::RecordInvalid) ? e.record.errors.full_messages.to_sentence : e.message ]
        @field_errors = {}
        render_form(:new)
      end

      def bulk_refuse(message)
        redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), alert: message
      end

      # The first reason the selection cannot take this action, or nil.
      def bulk_problem(rows, operation)
        count = ->(list) { "#{list.size} selected #{"transaction".pluralize(list.size)}" }
        eligible = FLAG_OPERATIONS.include?(operation) ? flaggable_transfers(rows) : []
        special = rows.select do |row|
          row.loan_kind.present? || row.balance_adjustment? ||
            ((row.transfer_account_id || row.transfer_transaction_id) && !eligible.include?(row))
        end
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

      # Require a live reciprocal pair in this plan. Split mirrors, tracking
      # transfers and payments are outside the cash transfer flag workflow.
      # Read both sides uncached on the in-transaction recheck as well.
      def flaggable_transfers(rows)
        transfers = rows.select(&:transfer_account_id)
        return [] if transfers.empty?

        Transaction.uncached do
          accounts = @budget.accounts.not_deleted.where(on_budget: true, type: MOVE_ACCOUNT_TYPES)
            .where(id: [ @account.id ] + transfers.map(&:transfer_account_id)).ids
          return [] unless accounts.include?(@account.id)

          pairs = @budget.transactions.not_deleted.where(id: transfers.map(&:transfer_transaction_id))
            .includes(:payee, :sub_transactions).index_by(&:id)
          transfers.select do |row|
            pair = pairs[row.transfer_transaction_id]
            pair && pair.transfer_transaction_id == row.id && pair.transfer_account_id == row.account_id &&
              pair.account_id == row.transfer_account_id && pair.account_id != row.account_id && accounts.include?(pair.account_id) &&
              pair.amount == -row.amount && pair.date == row.date && pair.loan_kind.nil? && !pair.balance_adjustment? &&
              row.sub_transactions.empty? && pair.sub_transactions.empty?
          end
        end
      end

      # #415 Approve, Reject, Match and Unmatch on imported rows. [reference]
      # fixtures/undocumented/register/import_review/*.json. Each is one Undo
      # step (group!); every check runs again inside the write transaction on
      # rows read fresh, so a double click or a second tab cannot do it twice.
      # [engineering] Approve is allowed on every posted row and writes only the
      # approval mark. Reject refuses what Delete refuses, and any row that is
      # already approved. One refusal refuses the whole action.
      def bulk_review(operation, ids, rows)
        problem = review_problem(rows, operation)
        return bulk_refuse("#{problem} Nothing was changed.") if problem

        changed = 0
        begin
          Transaction.transaction do
            rows = bulk_reread(ids)
            problem = review_problem(rows, operation)
            raise TransactionWriter::Invalid, problem if problem

            changed = review_apply(operation, rows)
          end
        rescue TransactionWriter::Invalid => e
          return bulk_refuse("#{e.message} Nothing was changed.")
        end
        announce_undo_notice
        redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), notice: review_notice(operation, rows.size, changed)
      end

      def review_problem(rows, operation)
        case operation
        when "reject"
          bulk_problem(rows, "delete") || begin
            approved = rows.select(&:approved)
            "#{approved.size} selected #{"transaction".pluralize(approved.size)} #{approved.size == 1 ? "is" : "are"} already approved. Only transactions that need approval can be rejected." if approved.any?
          end
        when "match"
          review_match.check_match(rows)
          nil
        when "unmatch"
          rows.reject(&:matched_transaction_id).any? ? "Every selected transaction must be matched to unmatch it." : rows.filter_map { |row| review_match.unmatch_problem(row) }.first
        end
      rescue TransactionMatch::Refused => e
        e.message
      end

      def review_match = TransactionMatch.new(@budget, writer)

      # Returns how many rows were changed.
      def review_apply(operation, rows)
        case operation
        when "approve"
          return 0 if rows.all?(&:approved)

          writer.group!("bulk_approve", rows) { rows.count { |row| writer.approve!(row) } }.to_i
        when "reject"
          writer.group!("bulk_reject", rows) { rows.each { |row| writer.destroy!(row) } }
          rows.size
        when "match"
          writer.group!("match", rows) { review_match.match!(rows) }
          rows.size
        when "unmatch"
          writer.group!("unmatch", rows + rows.map(&:matched_transaction)) { review_match.unmatch!(rows) }
          rows.size
        end
      end

      def review_notice(operation, total, changed)
        noun = "transaction".pluralize(total)
        case operation
        when "approve"
          return "The selected #{"transaction".pluralize(total)} #{total == 1 ? "is" : "are"} already approved." if changed.zero?

          notice = "#{changed} #{"transaction".pluralize(changed)} approved."
          changed == total ? notice : "#{notice} #{total - changed} already approved."
        when "reject" then "#{total} #{noun} rejected."
        when "match" then "Transactions matched."
        when "unmatch" then total == 1 ? "Transaction unmatched." : "#{total} transactions unmatched."
        end
      end

      def bulk_reread(ids, explain_deleted: false)
        Transaction.uncached do
          selected = @account.transactions.where(budget: @budget, public_id: ids)
          rows = selected.not_deleted.includes(:payee, :category, :matched_transaction, sub_transactions: [ :payee, :category ]).to_a
          if rows.size != ids.size
            # #478: distinguish a known deletion from a row gone from this
            # register for another reason (for example a Move).
            message = if explain_deleted && selected.where(deleted: true).exists?
              TransactionWriter::GONE
            else
              "Some selected transactions could not be found."
            end
            raise TransactionWriter::Gone, message
          end
          rows
        end
      end

      # #416 [engineering] Categorize uses the options the transaction form offers
      # for this account, without hidden categories. A split keeps its categories on
      # its lines; reconciled rows are allowed since no amount changes. Returns
      # [category, problem].
      def bulk_category(rows)
        return [ nil, "This account has no categories." ] unless @account.on_budget?
        return [ nil, "Choose a category." ] if params[:category_id].blank?

        category = category_options.find { |option| option.public_id == params[:category_id].to_s }
        return [ nil, "That category isn't available for this account." ] if category.nil? || categorize_hidden?(category)

        splits = rows.select { |r| r.sub_transactions.any? { |sub| !sub.deleted? } }
        return [ nil, "#{splits.size} selected #{"transaction".pluralize(splits.size)} #{splits.size == 1 ? "is a split" : "are splits"}. A split keeps its categories on its lines." ] if splits.any?

        fixed = rows.select { |r| r.opening_balance? && r.category_id != category.id }
        return [ nil, "#{fixed.size} selected #{"transaction".pluralize(fixed.size)} #{fixed.size == 1 ? "is a starting balance" : "are starting balances"}. A starting balance keeps its Inflow category." ] if fixed.any?

        [ category, nil ]
      end

      # The internal Inflow category is itself marked hidden but is offered.
      def categorize_hidden?(category)
        !category.internal? && (category.hidden? || category.category_group.hidden?)
      end

      def bulk_categorize_notice(total, same, category)
        notice = "#{total} #{"transaction".pluralize(total)} categorized as #{category.name}."
        same.zero? ? notice : "#{notice} #{same} already had it."
      end

      def movable_register_account?(account)
        account.on_budget? && !account.closed? && MOVE_ACCOUNT_TYPES.include?(account.type)
      end

      def move_destinations
        @budget.accounts.not_deleted.where(closed: false, on_budget: true, type: MOVE_ACCOUNT_TYPES).where.not(id: @account.id).order(:name, :id)
      end

      def bulk_step_kind(operation)
        operation.start_with?("flag:") ? "bulk_flag" : "bulk_#{operation}"
      end

      def bulk_apply(row, operation, memo, destination:, category: nil)
        case operation
        when "categorize"
          writer.update!(row, bulk_attributes(row).merge("category_id" => category.public_id), rebuild_subs: false) unless row.category_id == category.id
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
          if row.transfer_account_id
            # A full edit would synchronize the mirror. group! already records Undo.
            row.update!(flag_color: color, flag_name: nil)
          else
            writer.update!(row, bulk_attributes(row).except("flag_color", "flag_name").merge("flag_color" => color), rebuild_subs: false)
          end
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

      def edit_version(transaction)
        other = transaction.transfer_transaction_id && Transaction.uncached { Transaction.find_by(id: transaction.transfer_transaction_id) }
        parts = [ transaction.id, transaction.account_id, transaction.date, transaction.amount, transaction.payee_id, transaction.category_id,
                  transaction.memo.to_s, transaction.transfer_account_id, transaction.transfer_transaction_id, transaction.deleted? ]
        parts += [ other.id, other.account_id, other.date, other.amount, other.memo.to_s, other.transfer_transaction_id, other.deleted? ] if other
        Digest::SHA256.hexdigest(parts.join("|"))[0, 20]
      end

      # The fingerprint the editor form carries: the one it was opened on, kept
      # across a re-render for a validation error, or the current one.
      def form_version
        @form_version ||= params[:transaction_version].presence || edit_version(@transaction)
      end
      helper_method :form_version

      def stale_edit?(reload: false)
        submitted = params[:transaction_version].presence
        return false unless submitted

        Transaction.uncached { @transaction.reload } if reload
        edit_version(@transaction) != submitted
      end

      # Nothing was written. Saving the same values again (a retry or a double
      # click) is reported as saved; otherwise the editor comes back with the
      # typed values and the current ones named.
      def stale_edit_response
        Transaction.uncached { @transaction.reload }
        @form_version = edit_version(@transaction)
        current = stored_form
        @errors = validate(@form)
        if @errors.empty? && @field_errors.empty? && @form.slice(:date, :payee, :memo) == current.slice(:date, :payee, :memo) &&
           @amounts[:inflow].to_i - @amounts[:outflow].to_i == @transaction.amount.to_i &&
           (@transaction.transfer_account_id || @form[:category_id] == current[:category_id])
          return redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), notice: "Transaction saved."
        end

        amount = current[:outflow].present? ? "Outflow #{current[:outflow]}" : "Inflow #{current[:inflow].presence || "0.00"}"
        @stale_edit = true
        @errors = [ "This transaction was changed in another tab or window after you opened it. It now reads #{amount}, #{current[:payee].presence || "no payee"}, dated #{current[:date]}. Nothing was changed. Your entries are still in the form: Save to replace the newer version with them, or open the current version." ]
        @field_errors = {}
        render_form(:edit)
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

      # On POST, check only this payee.
      def current_suggestion?
        name = @form[:payee].downcase
        return false if PayeeText.transfer?(name)

        category = category_options.find { |option| option.public_id == @form[:category_id] && !option.hidden? }
        return false unless category

        saved_as = @budget.payees.not_deleted.named(@form[:payee]).limit(1).select(:id)
        payee_id = payees_with_category_suggestions.where(id: saved_as).pick(:id)
        return false unless payee_id

        ManualPayeeDefaults.new(@budget).category_ids(account: @account, payee_id: payee_id)[payee_id] == category.id
      end

      # False only for a memo-only edit. Every other field keeps the warning.
      def balance_field_changed?
        stored = form_from_transaction(@transaction)
        # Changed payee text counts, so an edit that links or unlinks a
        # transfer always asks. A kept transfer keeps its category too.
        return true unless payee_kept?(@form)
        return true if @form[:date] != stored[:date]
        return true if @transaction.transfer_account_id.nil? && @form[:category_id] != stored[:category_id]

        @amounts[:inflow].to_i - @amounts[:outflow].to_i != @transaction.amount.to_i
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

      def payee_record
        @transaction
      end

      def form_from_transaction(transaction)
        amount = transaction.amount.to_i
        {
          date: transaction.date.iso8601, payee: shown_payee(transaction), category_id: transaction.category&.public_id.to_s, memo: transaction.memo.to_s,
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
        errors << "Payee must be 200 characters or fewer." if form[:payee].length > 200 && !payee_kept?(form)
        errors.concat(transfer_errors(form[:payee])) unless payee_kept?(form)
        errors
      end

      def attributes_for(form)
        outflow = @amounts[:outflow].to_i
        inflow = @amounts[:inflow].to_i
        {
          "date" => form[:date], "amount" => inflow - outflow, "memo" => form[:memo], "payee_name" => form[:payee].presence,
          "category_id" => form[:category_id].presence
        }.tap do |attributes|
          if payee_kept?(form)
            # No payee or transfer key: the writer leaves both as they are.
            attributes.delete("payee_name")
            attributes.delete("category_id") if @transaction.transfer_account_id
            next
          end
          if (target = transfer_target(form.fetch(:payee)))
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

      def register_payee_name(transaction)
        target = transaction.transfer_account
        return register_card_payment_payee(target) if register_card_payment_side(transaction)

        target && payment_target?(target) ? transfer_label(target) : transaction.payee&.name
      end
      helper_method :register_payee_name

      def register_payment_category(transaction)
        transfer_category_label(transaction.transfer_account) if register_card_payment_side(transaction) == :source
      end
      helper_method :register_payment_category

      # The register labels a checking-to-card payment without turning the
      # transfer into a categorized ledger row. The posted pair does not
      # carry a schedule ID, so both observed entry paths use the same rule.
      def register_card_payment_side(transaction)
        direction, target_type, amounts = register_card_payment_direction
        target = transaction.transfer_account
        return unless direction && target&.on_budget? && target.budget_id == @account.budget_id && target.type == target_type
        return if transaction.is_a?(Transaction) ? transaction.transfer_transaction_id.nil? : direction == :counterpart

        direction if amounts.cover?(transaction.amount.to_i)
      end

      def register_card_payment_direction
        return unless @account.on_budget?

        case @account.type
        when "checking" then [ :source, "creditCard", (...0) ]
        when "creditCard" then [ :counterpart, "checking", (1..) ]
        end
      end

      def register_card_payment_payee(target)
        "#{PayeeText::PAYMENT_PREFIX}#{target.name}"
      end

      # Match just the synthetic strings the posted register renders. Existing
      # stored payee/category predicates remain independent. Schedule rows still
      # sit outside the posted register filter.
      def register_card_payment_search_ids
        direction, target_type, amounts = register_card_payment_direction
        query = NameCheck.key(@search)
        return unless direction && query.present?

        targets = @budget.accounts.where(on_budget: true, type: target_type)
        payee_ids = []
        category_ids = []
        targets.each do |target|
          payee_ids << target.id if NameCheck.key(register_card_payment_payee(target)).include?(query)
          if direction == :source && NameCheck.key(transfer_category_label(target)).include?(query)
            category_ids << target.id
          end
        end
        return if payee_ids.empty? && category_ids.empty?

        linked = @account.transactions.not_deleted.where(budget: @budget, amount: amounts).where.not(transfer_transaction_id: nil)
        by_payee = linked.where(transfer_account_id: payee_ids)
        # Stored categories and live split lines take precedence in the cell.
        by_category = linked.where(transfer_account_id: category_ids, category_id: nil)
                            .where.not(id: SubTransaction.not_deleted.select(:transaction_id))
        by_payee.or(by_category).select(:id)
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

      def category_options
        @category_options ||= begin
          options = PlanOrder.categories(@budget.categories.not_deleted.where(internal: false, payment_account_id: nil)).includes(:category_group).to_a
          inflow = inflow_category_option
          inflow ? ([ inflow ] + options) : options
        end
      end

      # #416 [reference] the Categorize menu lists Inflow first, then the plan's
      # groups. Hidden categories and groups are left out.
      def categorize_option_groups
        options = category_options.reject { |category| categorize_hidden?(category) }
        inflow, others = options.partition(&:internal?)
        groups = others.group_by(&:category_group).sort_by { |group, _| [ group.position || 0, group.id ] }
        groups = groups.map { |group, categories| [ group.name, categories.sort_by { |c| [ c.position || 0, c.id ] }.map { |c| [ c.name, c.public_id ] } ] }
        groups.unshift([ "Inflow", inflow.map { |c| [ c.name, c.public_id ] } ]) if inflow.any?
        groups
      end
      helper_method :categorize_option_groups

      # #397 the rule lives in Account#inflow_category_option; a row that already
      # carries the category keeps it as an option so saving another field
      # does not drop it.
      def inflow_category_option
        @inflow_category_option ||= @account.inflow_category_option(keeping: @transaction&.category)
      end
      helper_method :category_options

      # #60 TX-01, #579 PAYEE-02. Hidden/deleted categories are never filled.
      def payee_last_categories
        @payee_last_categories ||= begin
          defaults = ManualPayeeDefaults.new(@budget).category_ids(account: @account)
          options_by_id = category_options.index_by(&:id)
          payees_with_category_suggestions.order(:id).filter_map do |payee|
            category = options_by_id[defaults[payee.id]]
            [ payee.name, category.public_id ] if category && !category.hidden?
          end.group_by { |name, _| NameCheck.key(name) }
        end
      end

      # #459 data attributes for one payee option. Existing duplicates share a
      # key: the exact spelling gets its own category, and the lowest id is
      # marked for text that matches neither spelling exactly.
      def payee_category_data(name)
        candidates = payee_last_categories[NameCheck.key(name)]
        return {} unless candidates

        match = candidates.find { |candidate, _| candidate == name }
        return {} unless match

        { category_default: match.last, payee_first: match.equal?(candidates.first) || nil }
      end
      helper_method :payee_category_data
  end
end
