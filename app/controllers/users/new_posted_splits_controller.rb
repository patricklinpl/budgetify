module Users
  # #414: start and edit an ordinary posted split before there is any row in
  # the register. A plain POST passes the form fields between draft steps; only
  # Save writes the parent and all category lines through the transaction writer.
  class NewPostedSplitsController < ApplicationController
    include SplitEditing
    include TransferPayeeText

    before_action :refuse_closed_account

    def create
      @parent = parent_fields
      case params[:split_action]
      when "start"
        @total = @parent.slice(:outflow, :inflow)
        @rows = Array.new(EXTRA_ROWS) { blank_row }
        @errors, @field_errors, @row_errors = [], {}, {}
        rerender(:ok)
      when "add_row"
        read_form
        @rows << blank_row if @rows.size < MAX_ROWS
        rerender(:ok)
      when "adjust"
        read_form
        @manual_adjustment = true
        rerender(:ok)
      when "save"
        read_form
        validate_parent
        return rerender(:unprocessable_entity) if @errors.any? || @field_errors.any? || @row_errors.any?

        save
      else
        head :bad_request
      end
    end

    private
      def parent_fields
        raw = params[:transaction]
        raw = raw.is_a?(ActionController::Parameters) ? raw.permit(:date, :payee, :memo, :outflow, :inflow) : {}
        { date: raw[:date].to_s, payee: raw[:payee].to_s.strip, memo: raw[:memo].to_s,
          outflow: raw[:outflow].to_s.strip, inflow: raw[:inflow].to_s.strip }
      end

      def validate_parent
        @errors << "Enter a date." if @parent[:date].blank?
        @errors << "Payee must be 200 characters or fewer." if @parent[:payee].length > 200
        @errors.concat(transfer_errors(@parent[:payee]))
        @errors << "This editor creates ordinary posted splits, not transfers." if transfer_target(@parent[:payee])
      end

      def save
        total, entries = balanced_entries
        return if entries.nil?

        writer = TransactionWriter.new(@budget, history: undo_history)
        @account.with_lock do
          raise TransactionWriter::Invalid, closed_message if @account.closed? || @account.deleted?

          row = writer.build("account_id" => @account.public_id, "date" => @parent[:date], "amount" => total,
            "memo" => @parent[:memo], "payee_name" => @parent[:payee].presence, "subtransactions" => entries.map { |entry| entry_for(entry) })
          writer.persist_new!(row)
        end
        announce_undo_notice
        keep_undo_history_for(register_path)
        redirect_to register_path, notice: "Split saved.", status: :see_other
      rescue TransactionWriter::Invalid => error
        fail_with(error.message)
      end

      def stored_lines = []

      def payee_record = nil

      def row_payee_errors(row, _index)
        row[:payee].present? ? [ "This editor creates category split rows, not rows with separate payees." ] : []
      end

      def closed_message = "A closed account can't take new transactions."

      def register_path = users_budget_account_transactions_path(@budget.public_id, @account.public_id)

      def refuse_closed_account
        redirect_to register_path, alert: closed_message, status: :see_other if @account.closed?
      end
  end
      end
