module Users
  # Edit Charge / Delete Charge for a recorded loan Interest, Fee or Credit
  # (#66 LOAN-07). [reference, audit 2026-11-23] clicking an existing charge
  # opens Edit Charge; saving a new amount moves the loan balance only (cash,
  # payments and the paired category are untouched); Delete Charge removes
  # the row immediately, without a second confirmation. The charge kind
  # stays fixed: YNAB's editor changes amount, date and memo.
  class LoanChargesController < ApplicationController
    layout "app_shell"

    AMOUNT_PATTERN = /\A\d{1,12}(\.\d{1,2})?\z/

    before_action :set_budget
    before_action :set_account
    before_action :set_charge

    def edit
      @form = form_from_charge
      @errors = []
    end

    def update
      @form = form_from_params
      @errors = validate(@form)
      return render(:edit, status: :unprocessable_entity) if @errors.any?

      sign = Account::LOAN_ACTIVITY.fetch(@charge.loan_kind)
      Transaction.transaction do
        writer.update!(@charge, { "date" => @form[:date], "amount" => sign * (BigDecimal(@form[:amount]) * 1000).to_i, "memo" => @form[:memo].presence }, rebuild_subs: false)
      end
      announce_undo_notice
      redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), notice: "Charge saved."
    rescue TransactionWriter::Invalid => e
      @errors = [ e.message ]
      render :edit, status: :unprocessable_entity
    end

    # [reference] Delete Charge removes the row immediately; there is no
    # second confirmation.
    def destroy
      Transaction.transaction { writer.destroy!(@charge) }
      announce_undo_notice
      redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), notice: "Charge deleted."
    rescue TransactionWriter::Invalid => e
      # #472 deleted by another request since it was looked up.
      redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), alert: e.message
    end

    private
      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end

      def set_account
        @account = @budget.accounts.not_deleted.find_by!(public_id: params[:account_public_id])
        raise ActiveRecord::RecordNotFound unless @account.loan?
      end

      def set_charge
        # Recorded charges only: a payment's estimated-interest and escrow
        # side rows (#66 LOAN-08) are not editable here.
        @charge = @budget.transactions.not_deleted.find_by!(public_id: params[:public_id], account_id: @account.id, loan_kind: Account::LOAN_ACTIVITY.keys)
      end

      def writer
        @writer ||= TransactionWriter.new(@budget, history: undo_history)
      end

      def form_from_charge
        { amount: format("%.2f", @charge.amount.to_i.abs / 1000.0), date: @charge.date.iso8601, memo: @charge.memo.to_s }
      end

      def form_from_params
        raw = params[:charge].is_a?(ActionController::Parameters) ? params[:charge].permit(:amount, :date, :memo) : ActionController::Parameters.new.permit
        { amount: raw[:amount].to_s.strip, date: raw[:date].to_s, memo: raw[:memo].to_s }
      end

      def validate(form)
        errors = []
        errors << "Enter an amount above zero, such as 20.00." unless form[:amount].match?(AMOUNT_PATTERN) && BigDecimal(form[:amount]).positive?
        begin
          date = Date.iso8601(form[:date])
          errors << "The date cannot be in the future." if date > Date.current
        rescue ArgumentError, TypeError
          errors << "Enter a valid date."
        end
        errors << "The memo can be up to 200 characters." if form[:memo].length > 200
        errors
      end
  end
end
