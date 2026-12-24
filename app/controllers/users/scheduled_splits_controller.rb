module Users
  # Split editor for one scheduled transaction (#407). It is the split editor
  # of a transaction (SplitEditing) with the lines kept on the schedule:
  # nothing is posted and no balance moves until the schedule is entered.
  # Saving marks the old lines deleted, creates the new ones, sets the
  # schedule's amount to the total and clears its category, as one Undo step.
  class ScheduledSplitsController < ApplicationController
    include SplitEditing
    include ScheduledPayeeText

    before_action :set_scheduled

    def edit
      load_editor(@scheduled.amount)
    end

    private
      def save
        total, entries = balanced_entries
        return if entries.nil?

        ScheduledTransaction.transaction do
          @scheduled.lock!
          raise TransactionWriter::Invalid, ScheduledEntry::ALREADY_GONE if @scheduled.deleted
          raise TransactionWriter::Invalid, TRANSFER_REFUSED if @scheduled.transfer_account_id
          raise TransactionWriter::Invalid, stale_message if stale?(@scheduled.lines.to_a)

          if @scheduled.payee&.transfer_payee?
            raise TransactionWriter::Invalid, "Edit the scheduled transaction to choose a different parent payee before saving split rows."
          end

          before = images
          replace_lines(entries)
          # The save also advances the schedule's knowledge, so a delta request returns it.
          @scheduled.update!(amount: total, category: nil)
          undo_history&.record!(kind: :split_scheduled, before: before, after: images)
        end
        announce_undo_notice
        register_path = users_budget_account_transactions_path(@budget.public_id, @account.public_id)
        keep_undo_history_for(register_path)
        redirect_to register_path, notice: "Split saved."
      rescue TransactionWriter::Invalid => e
        @scheduled.reload
        fail_with(e.message)
      end

      TRANSFER_REFUSED = "A scheduled transfer cannot be split here. To split money into a transfer, split an ordinary scheduled transaction and choose To/From an account as a row's payee. Nothing was changed.".freeze

      # The writer resolves each row's payee, category and transfer exactly as
      # for a posted split; its unsaved lines are copied onto the schedule.
      def replace_lines(entries)
        draft = @budget.transactions.new(account: @account)
        attributes = entries.map { |row| entry_for(row) }
        attributes.each { |entry| scheduled_named_payee(entry["payee_name"]) }
        TransactionWriter.new(@budget).build_sub_transactions(draft, attributes)
        @scheduled.scheduled_sub_transactions.not_deleted.find_each { |line| line.update!(deleted: true) }
        draft.sub_transactions.each do |line|
          @scheduled.scheduled_sub_transactions.create!(line.slice(:amount, :memo, :payee_id, :category_id, :transfer_account_id))
        end
      end

      def images
        id = @scheduled.id
        {
          "tx" => {}, "sub" => {},
          "sched" => { id.to_s => @scheduled.attributes.slice(*UndoSnapshot::SCHED_FIELDS).as_json },
          UndoSnapshot::LINES_KEY => UndoSnapshot.lines_image([ id ])
        }
      end

      def split_record = @scheduled

      def edit_path = edit_users_budget_account_scheduled_transaction_split_path(@budget.public_id, @account.public_id, @scheduled.public_id)

      def stale_message
        helpers.safe_join([ "This scheduled transaction changed since the page was loaded. ", helpers.link_to("Open it again", edit_path), " to see the current version." ])
      end

      def stored_lines
        @stored_lines ||= @scheduled.lines.includes(:category, :payee, :transfer_account).to_a
      end

      def set_scheduled
        @scheduled = @budget.scheduled_transactions.not_deleted.find_by!(public_id: params[:scheduled_transaction_public_id], account_id: @account.id)
        return unless @scheduled.transfer_account_id.present?

        redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), alert: TRANSFER_REFUSED
      end
  end
end
