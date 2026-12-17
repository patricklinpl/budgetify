module Users
  # Edit Balance Adjustment / Delete Adjustment for a row written by
  # Account#adjust_balance! (#66 LOAN-08 item 8). [reference, captured
  # 2026-12-02] the adjustment row opens its own dialog with fields Date,
  # Balance Adjustment Amount and Memo, and buttons Delete Adjustment,
  # Cancel and Save; the dialog carries the explainer text rendered in the
  # view. Saving keeps the row's category: an on-budget adjustment sits in
  # "Inflow: Ready to Assign" (#405), so editing it also moves Ready to
  # Assign, while a tracking or loan adjustment has no category and moves the
  # account balance only. Delete Adjustment removes the row, restoring the
  # balance.
  class BalanceAdjustmentsController < ApplicationController
    layout "app_shell"

    # Signed: an upward adjustment (more owed on a loan) is negative, like
    # the register row. [engineering] the captured dialog showed a positive
    # amount; the negative case was not captured.
    AMOUNT_PATTERN = /\A-?\d{1,12}(\.\d{1,2})?\z/

    before_action :set_budget
    before_action :set_account
    before_action :set_adjustment

    def edit
      @form = form_from_adjustment
      @errors = []
    end

    def update
      @form = form_from_params
      @errors = validate(@form)
      return render(:edit, status: :unprocessable_entity) if @errors.any?

      Transaction.transaction do
        writer.update!(@adjustment, { "date" => @form[:date], "amount" => (BigDecimal(@form[:amount]) * 1000).to_i, "memo" => @form[:memo].presence }, rebuild_subs: false)
      end
      announce_undo_notice
      redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), notice: "Adjustment saved."
    rescue TransactionWriter::Invalid => e
      @errors = [ e.message ]
      render :edit, status: :unprocessable_entity
    end

    # [reference, captured 2026-12-02] Delete Adjustment removes the row
    # from the dialog; no confirmation step was recorded.
    def destroy
      Transaction.transaction { writer.destroy!(@adjustment) }
      announce_undo_notice
      redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), notice: "Adjustment deleted."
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
      end

      def set_adjustment
        @adjustment = @budget.transactions.not_deleted.joins(:payee).where(account_id: @account.id).where("name_key(payees.name) = ?", NameCheck.key(Account::ADJUSTMENT_PAYEE_NAME)).find_by!(public_id: params[:public_id])
      end

      def writer
        @writer ||= TransactionWriter.new(@budget, history: undo_history)
      end

      def form_from_adjustment
        { amount: format("%.2f", @adjustment.amount.to_i / 1000.0), date: @adjustment.date.iso8601, memo: @adjustment.memo.to_s }
      end

      def form_from_params
        raw = params[:adjustment].is_a?(ActionController::Parameters) ? params[:adjustment].permit(:amount, :date, :memo) : ActionController::Parameters.new.permit
        { amount: raw[:amount].to_s.strip.gsub(/[$,]/, ""), date: raw[:date].to_s, memo: raw[:memo].to_s }
      end

      def validate(form)
        errors = []
        if !form[:amount].match?(AMOUNT_PATTERN)
          errors << "Enter the adjustment amount as a number such as 50.00 or -50.00."
        elsif BigDecimal(form[:amount]).zero?
          # [engineering] a zero adjustment is refused; Delete Adjustment is
          # the captured way to remove the row.
          errors << "Enter an amount other than zero. To remove the adjustment, use Delete Adjustment."
        end
        begin
          Date.iso8601(form[:date])
        rescue ArgumentError, TypeError
          errors << "Enter a valid date."
        end
        errors << "The memo can be up to 200 characters." if form[:memo].length > 200
        errors
      end
  end
end
