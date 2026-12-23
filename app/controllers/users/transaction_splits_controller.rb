module Users
  # Split editor for one transaction (issue #60, slice 3): the parent total and
  # child rows (category, memo, outflow or inflow each, so mixed signs work).
  # Saving needs the children to add up to the total. When they do not, the
  # editor shows the mismatch and saves nothing; "Update Total" sets the total
  # to the children's sum in the form, and "Adjust Manually" returns to the
  # editor with the values kept (audit TX-SPLIT-01 to 04). A row's Payee can be
  # "To/From <account>": the row becomes a split transfer and the writer keeps
  # a counterpart row in that account (#60 split-transfer children).
  # Auto-Distribute previews the amounts in the browser. Writes go through
  # TransactionWriter; effects
  # follow the writer: the account moves by the parent once, each child moves
  # its own category or, for a transfer row, the other account. The form and
  # the row rules are shared with a scheduled transaction's split editor
  # (SplitEditing, #407).
  class TransactionSplitsController < ApplicationController
    include SplitEditing

    before_action :set_transaction

    def edit
      load_editor(@transaction.amount)
    end

    private
      def save
        total, entries = balanced_entries
        return if entries.nil?

        # Reference checks: changing the parent total on a reconciled split
        # warns; memo-only edits and moving amounts between children at the
        # same total do not. Mismatch and input errors are refused above first.
        if @transaction.cleared == "reconciled" && params[:confirm_reconciled] != "1" && total != @transaction.amount.to_i
          @reconciled_warning = params[:confirm_reconciled] != "0"
          return rerender(:unprocessable_entity)
        end

        begin
          Transaction.transaction do
            @transaction.lock!
            if @transaction.transfer_account_id
              raise TransactionWriter::Invalid, stale_message unless editable_split_transfer?
              if entries.any? { |row| row[:transfer_account] }
                raise TransactionWriter::Invalid, "This transaction already transfers the full amount. Use categories instead of another transfer in the split. Nothing was changed."
              end
            end
            raise TransactionWriter::Invalid, stale_message if stale?(@transaction.sub_transactions.not_deleted.includes(:payee, :transfer_account).reorder(:id).to_a)

            writer.update!(@transaction, attributes_for(total, entries), rebuild_subs: true)
          end
        rescue TransactionWriter::Invalid => e
          return fail_with(e.message)
        end
        announce_undo_notice
        register_path = users_budget_account_transactions_path(@budget.public_id, @account.public_id)
        keep_undo_history_for(register_path)
        redirect_to register_path, notice: "Split saved."
      end

      def attributes_for(total, entries)
        {
          "amount" => total, "category_id" => nil,
          "flag_color" => @transaction.flag_color, "flag_name" => @transaction.flag_name,
          "subtransactions" => entries.map { |row| entry_for(row) }
        }
      end

      def stored_lines
        @stored_lines ||= @transaction.sub_transactions.not_deleted.includes(:category, :payee, :transfer_account).order(:id).to_a
      end

      def split_record = @transaction

      def edit_path = edit_users_budget_account_transaction_split_path(@budget.public_id, @account.public_id, @transaction.public_id)

      def stale_message
        helpers.safe_join([ "This transaction changed since the page was loaded. ", helpers.link_to("Open it again", edit_path), " to see the current version." ])
      end

      def stored_total = money_pair(@transaction.amount.to_i)
      helper_method :stored_total

      def set_transaction
        @transaction = @budget.transactions.not_deleted.find_by!(public_id: params[:transaction_public_id], account_id: @account.id)
        return unless @transaction.transfer_account_id.present?

        return if editable_split_transfer?

        redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), alert: "A transfer cannot be split here. To split money into a transfer, split an ordinary transaction and choose To/From an account as a row's payee. Nothing was changed."
      end

      # Existing category splits belong to the budget side of a tracking or
      # loan transfer. Keep ordinary transfers and counterparts out of this editor.
      def editable_split_transfer?
        target = @transaction.transfer_account
        @account.on_budget? && !@account.loan? && (target.tracking? || target.loan?) &&
          @transaction.sub_transactions.not_deleted.exists?
      end

      def writer
        @writer ||= TransactionWriter.new(@budget, history: undo_history)
      end
  end
end
