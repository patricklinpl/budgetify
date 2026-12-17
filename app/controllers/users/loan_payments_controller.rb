module Users
  # Edit Payment / Delete Payment for a recorded loan payment (#66 LOAN-08).
  # [reference, audit 2026-12-01] a payment row on the loan's activity opens
  # Edit Payment ("Editing it here will change it in both places"): Payment
  # Amount, From Account, Date and Memo. Saving syncs the counterpart row in
  # the account the payment came from; Delete Payment removes the payment
  # immediately, without a second confirmation, reversing both sides (the
  # source account, the paired category and the loan balance).
  #
  # The pair: the source row carries payee "Payment: <loan name>" and the
  # paired category; its transfer mirror is the row on the loan register.
  # All writes go to the source row and TransactionWriter keeps the mirror
  # in sync. [engineering] any transfer row on a loan register is treated as
  # a payment row, because a transfer into a loan is how a payment is
  # represented. [reference: fixtures/undocumented/transfers/add/
  # checking_to_car_loan.json] YNAB treats a hand-made register transfer to
  # a loan as a payment too.
  class LoanPaymentsController < ApplicationController
    layout "app_shell"

    AMOUNT_PATTERN = /\A\d{1,12}(\.\d{1,2})?\z/

    before_action :set_budget
    before_action :set_account
    before_action :set_payment

    def edit
      @form = form_from_payment
      @errors = []
    end

    def update
      @form = form_from_params
      @errors = validate(@form)
      return render(:edit, status: :unprocessable_entity) if @errors.any?

      new_from = @budget.accounts.not_deleted.find_by(public_id: @form[:from_account_id])
      begin
        Transaction.transaction do
          # The account move rides inside the writer's tracked step:
          # update! reverses the old account's effects, moves the row,
          # sync_transfer! re-links the mirror (transfer_account and payee)
          # and the new effects apply, all inside one Undo step.
          # [engineering] An amount field left as it was shown (two decimals)
          # sends no amount, so a stored -12.345 is kept (#457).
          changes = { "date" => @form[:date], "memo" => @form[:memo].presence }
          changes["amount"] = -(BigDecimal(@form[:amount]) * 1000).to_i unless @form[:amount] == form_from_payment[:amount]
          writer.update!(@source, changes, rebuild_subs: false, move_to_account: new_from)
        end
      rescue TransactionWriter::Invalid => e
        @errors = [ e.message ]
        return render :edit, status: :unprocessable_entity
      end
      announce_undo_notice
      redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), notice: "Payment saved."
    end

    # [reference] Delete Payment removes the payment immediately; there is no
    # second confirmation.
    def destroy
      Transaction.transaction { writer.destroy!(@source) }
      announce_undo_notice
      redirect_to users_budget_account_transactions_path(@budget.public_id, @account.public_id), notice: "Payment deleted."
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

      # The mirror row named in the URL sits on this loan's register; the
      # source row it points to is the row that is edited and deleted.
      def set_payment
        @mirror = @budget.transactions.not_deleted.find_by!(public_id: params[:public_id], account_id: @account.id)
        @source = @mirror.transfer_transaction
        raise ActiveRecord::RecordNotFound if @source.nil? || @source.deleted? || @mirror.transfer_account_id != @source.account_id
      end

      def writer
        @writer ||= TransactionWriter.new(@budget, history: undo_history)
      end

      def form_from_payment
        { amount: format("%.2f", @source.amount.to_i.abs / 1000.0), date: @source.date.iso8601,
          memo: @source.memo.to_s, from_account_id: @source.account.public_id }
      end

      def form_from_params
        raw = params[:payment].is_a?(ActionController::Parameters) ? params[:payment].permit(:amount, :date, :memo, :from_account_id) : ActionController::Parameters.new.permit
        { amount: raw[:amount].to_s.strip, date: raw[:date].to_s, memo: raw[:memo].to_s, from_account_id: raw[:from_account_id].to_s }
      end

      def from_accounts
        @budget.accounts.not_deleted.where(type: Account::LOAN_PAYMENT_SOURCES, closed: false).where.not(id: @account.id).order(:name)
      end
      helper_method :from_accounts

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
        from = @budget.accounts.not_deleted.find_by(public_id: form[:from_account_id])
        if from.nil? || from.id == @account.id || !Account::LOAN_PAYMENT_SOURCES.include?(from.type) || from.closed?
          errors << "Choose an account to pay from."
        end
        errors
      end
  end
end
