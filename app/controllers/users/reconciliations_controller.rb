module Users
  # Reconcile an account (#63 REC-01 to REC-03). The page asks whether the
  # account balance matches the cleared balance. Yes marks the cleared rows
  # reconciled. No takes the statement balance, shows the difference and, after
  # confirmation, records one adjustment and marks the rows. Invalid text is kept
  # with an error and nothing changes. Every lookup is scoped to the current
  # user's plan; other ids are a 404. A reconciliation is one Undo step (REC-05);
  # the reconciled-row edit and delete warnings (REC-04, REC-05) live in the
  # transaction editors.
  class ReconciliationsController < ApplicationController
    layout "app_shell"

    before_action :set_budget
    before_action :set_account

    def show
      @stamp = @account.reconciled_stamp
      @entered = ""
      @errors = []
      @review = nil
    end

    def create
      # A review page keeps the stamp its question was asked with, so a
      # reconciliation finished meanwhile still stops the final step.
      @stamp = expected_stamp || @account.reconciled_stamp
      return refuse("This account is closed. Reopen it before reconciling.") if @account.closed?

      if params[:answer] == "yes"
        return finish { @account.reconcile!(history: undo_history, expected_stamp: expected_stamp, expected_cleared: expected_cleared) }
      end

      @entered = params[:balance].to_s.strip
      parsed = AssignedExpression.parse(@entered)
      return fail_with([ parsed.error ]) if parsed.error

      @review = { entered: parsed.milliunits, difference: parsed.milliunits - @account.cleared_balance }
      return finish { @account.reconcile!(entered: parsed.milliunits, history: undo_history, expected_stamp: expected_stamp, expected_cleared: expected_cleared) } if params[:step] == "finish"

      @confirm_adjustment = params[:step] == "confirm_adjustment"
      @errors = []
      render :show
    end

    private
      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end

      def set_account
        @account = @budget.accounts.not_deleted.find_by!(public_id: params[:account_public_id])
      end

      # The reconciled stamp the form was drawn with. A form without one (an
      # older page, a script) is not guarded.
      def expected_stamp
        params.key?(:reconciled_stamp) ? params[:reconciled_stamp].to_s : nil
      end

      # The cleared balance (milliunits) the form displayed. A form without one
      # is not guarded; a malformed one can never match, so it is stale.
      def expected_cleared
        return nil unless params.key?(:expected_cleared)

        raw = params[:expected_cleared].to_s
        raw.match?(/\A-?\d{1,15}\z/) ? raw.to_i : :malformed
      end

      def finish
        result = yield
        notice = if result.adjustment
          "Reconciled. One adjustment of #{money_text(result.difference)} was recorded."
        else
          "Reconciled."
        end
        keep_undo_history_for(users_budget_account_transactions_path(@budget.public_id, @account.public_id))
        announce_undo_notice
        redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), notice: notice
      rescue Account::Blocked => e
        refuse(e.message)
      rescue Account::ClearedBalanceChanged => e
        # #63 REC-06: the cleared balance moved after it was shown. Nothing is
        # written; show the new balance and ask again.
        # One reloaded balance feeds the notice, the difference and the form's
        # expected value (the view reads it from @account), so a further change
        # between the refusal and this reload cannot make them disagree.
        @account.reload
        @stamp = @account.reconciled_stamp
        reloaded = @account.cleared_balance
        @stale = true
        @errors = [ "Your cleared balance changed to #{money_text(reloaded)} since this page was shown." ]
        if @review
          @review = { entered: @review[:entered], difference: @review[:entered] - reloaded }
          @confirm_adjustment = false
        end
        @entered ||= ""
        render :show, status: :conflict
      rescue Account::AlreadyReconciled
        # [engineering] #63 REC-06: a repeated or stale finish (double click,
        # retried request, second tab) is answered with the register and
        # writes nothing more: no second Undo step, no second adjustment.
        keep_undo_history_for(users_budget_account_transactions_path(@budget.public_id, @account.public_id))
        announce_undo_notice
        redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id),
          notice: "This account was already reconciled since that page opened. Nothing more was changed."
      end

      def refuse(message)
        fail_with([ message ])
      end

      def fail_with(errors)
        @errors = errors
        @entered ||= ""
        @review = nil
        render :show, status: :unprocessable_entity
      end

      def money_text(value)
        @budget.currency_format.format_milliunits(value.to_i)
      end
      helper_method :money_text
  end
end
