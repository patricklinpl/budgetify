module Users
  # #65 FLAG-01 Edit Flags dialog. [reference, captured 2026-12-05] six text
  # fields that hold a custom name only; an empty field restores the default
  # color name; Done saves and the new name shows at once; Cancel discards.
  # [engineering] The names belong to the plan and are posted as a form, so the
  # menu shows them on the redirect. Not observed: the maximum length, duplicate
  # names, whitespace-only names. Whitespace is squeezed and a blank name is the
  # default. A rename is not an Undo step (Undo after a rename was observed only
  # together with applying a flag, so it is not claimed).
  class FlagNamesController < ApplicationController
    before_action :set_budget
    before_action :set_account

    def update
      # Strong params: flag_names must be a map of color to text. A string, an array or a
      # nested value is refused with a message, never a 500. Unknown colors are ignored.
      raw = params[:flag_names]
      return refuse unless raw.nil? || raw.is_a?(ActionController::Parameters)

      names = (raw || ActionController::Parameters.new).permit(*Transaction::FLAG_COLORS).to_h
      return refuse if raw && names.size != raw.to_unsafe_h.slice(*Transaction::FLAG_COLORS).size

      @budget.assign_flag_names(names)
      if @budget.save
        redirect_to register_path, notice: "Flag names saved."
      else
        redirect_to register_path, alert: "#{@budget.errors.full_messages.to_sentence} Nothing was changed."
      end
    end

    private
      def refuse
        redirect_to register_path, alert: "The flag names were not in the expected form. Nothing was changed."
      end

      def register_path = users_budget_account_transactions_path(@budget.public_id, @account.public_id)

      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end

      def set_account
        @account = @budget.accounts.not_deleted.find_by!(public_id: params[:account_public_id])
      end
  end
end
