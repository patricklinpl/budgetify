module Users
  # #66 LOAN-08 (#298): Update Balance on a loan is a multi-step wizard
  # [reference, captured 2026-12-02], not one form:
  #   1. "Is your current balance at your lender -$X?" No / Yes.
  #      Yes writes no transaction and advances the account's Updated
  #      timestamp, then shows the success step.
  #   2. No: "Current balance at your financial institution" field, Next.
  #   3. Difference (entered minus recorded, signed), "The balance recorded
  #      in Budgetify doesn't match your account..." (brand substituted),
  #      Interest rate prefilled with the current rate, and "Keep this new
  #      interest rate going forward" checked by default.
  #   4. Summary "...we'll create a balance adjustment to get you back on
  #      track." with a Changes list: Balance Adjustment +$X, and when the
  #      rate changed with keep checked "Your interest rate has been changed
  #      to R% for <Month> and going forward."
  #   5. "Your balance has been updated! Time for the reconciliation dance."
  #      + "Remember to update your balance before making a payment to get
  #      the most accurate information." Done returns to the register.
  # The wizard-posted adjustment carries the memo "Entered automatically by
  # Budgetify" [reference, brand substituted].
  # Unverified (noted on the PR): keep-UNCHECKED semantics for a changed
  # rate (left unchanged here), and the No path with an equal balance
  # (treated like Yes: no adjustment).
  class BalanceUpdatesController < ApplicationController
    layout "app_shell"

    BALANCE_PATTERN = /\A-?\d{1,12}(\.\d{1,2})?\z/
    RATE_PATTERN = /\A\d{1,3}(\.\d{1,4})?\z/

    before_action :set_budget
    before_action :set_account

    def show
      @step = 1
    end

    # Step transitions re-render the same page from a POST. Turbo Drive
    # only swaps the body on a redirect or a 4xx/5xx response, so every
    # re-render (valid or not) answers 422; GET show stays 200.
    def create
      @step = params[:step].to_i
      case @step
      when 1
        if params[:matches] == "yes"
          # [reference] Yes writes no transaction; the Updated timestamp moves.
          @account.mark_balance_checked!
          @step = 5
        else
          @step = 2
        end
        render :show, status: :unprocessable_entity
      when 2
        @entered = params[:balance].to_s.strip.gsub(/[$,]/, "")
        unless @entered.match?(BALANCE_PATTERN)
          @error = "Enter the balance as a number such as 9750.00 or -9750.00."
          @step = 2
          return render(:show, status: :unprocessable_entity)
        end
        @step = 3
        render :show, status: :unprocessable_entity
      when 3
        @entered = params[:balance].to_s.strip.gsub(/[$,]/, "")
        @rate = params[:rate].to_s.strip
        @keep = params[:keep] == "1"
        # Re-validate: a tampered POST must never reach the view's
        # BigDecimal(@entered) and raise.
        unless @entered.match?(BALANCE_PATTERN)
          @error = "Enter the balance as a number such as 9750.00 or -9750.00."
          @step = 2
          return render(:show, status: :unprocessable_entity)
        end
        unless @rate.match?(RATE_PATTERN) && BigDecimal(@rate) <= 100
          @error = "Enter the interest rate as a number between 0 and 100."
          @step = 3
          return render(:show, status: :unprocessable_entity)
        end
        @step = 4
        render :show, status: :unprocessable_entity
      when 4
        # Re-validate before committing: a tampered POST with a malformed
        # balance or rate must answer 422, never BigDecimal::ArgumentError.
        @entered = params[:balance].to_s.strip.gsub(/[$,]/, "")
        @rate = params[:rate].to_s.strip
        keep = params[:keep] == "1"
        unless @entered.match?(BALANCE_PATTERN)
          @error = "Enter the balance as a number such as 9750.00 or -9750.00."
          @step = 2
          return render(:show, status: :unprocessable_entity)
        end
        unless @rate.match?(RATE_PATTERN) && BigDecimal(@rate) <= 100
          @error = "Enter the interest rate as a number between 0 and 100."
          @step = 3
          @keep = keep
          return render(:show, status: :unprocessable_entity)
        end
        entered_milli = (BigDecimal(@entered) * 1000).to_i
        rate = BigDecimal(@rate)
        if entered_milli - @account.balance == 0
          # [engineering] unverified: an equal balance was not captured;
          # treated like the Yes path (no adjustment).
          @account.mark_balance_checked!
        else
          @account.adjust_balance!(entered_milli, memo: Account::WIZARD_ADJUSTMENT_MEMO)
          @account.mark_balance_checked!
        end
        @account.update!(interest_rate: rate) if keep && rate != @account.interest_rate
        @step = 5
        render :show, status: :unprocessable_entity
      else
        redirect_to users_budget_account_balance_update_path(@budget.public_id, @account.public_id)
      end
    rescue Account::Blocked => e
      @error = e.message
      @step = 2
      render :show, status: :unprocessable_entity
    end

    private
      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end

      def set_account
        # [engineering] the wizard was captured on loans only; tracking
        # accounts keep the edit page's single adjust form.
        @account = @budget.accounts.not_deleted.find_by!(public_id: params[:account_public_id])
        raise ActiveRecord::RecordNotFound unless @account.loan?
      end
  end
end
