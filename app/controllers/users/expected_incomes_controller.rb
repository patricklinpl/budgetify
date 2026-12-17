module Users
  # Expected Income in "Cost to Be Me" (#413). One amount per plan, so there is
  # no month in the path. [reference] fixtures/undocumented/expected_income/.
  # The v1 API and the plan's knowledge do not change: the OpenAPI spec has no
  # field for it (see Budget#save_expected_income!).
  class ExpectedIncomesController < ApplicationController
    MISSING_AMOUNT_MESSAGE = "Expected Income was not submitted as text. Enter an amount, or leave the field blank to clear it.".freeze
    NEGATIVE_MESSAGE = "Enter 0.00 or more.".freeze

    def update
      @budget = Current.user.budgets.not_deleted.find_by!(public_id: params[:budget_public_id])
      text = amount_text
      return refuse("", MISSING_AMOUNT_MESSAGE) if text.nil?

      amount, error = parse(text)
      return refuse(text, error) if error

      changed = @budget.save_expected_income!(amount, history: undo_history)
      announce_undo_notice
      path = return_path
      # The Undo history belongs to the page-load token: the redirect back is a
      # plain GET and would look like a reload. Keep the prior history even
      # when the amount was unchanged and no step was recorded.
      keep_undo_history_for(path.split("?", 2).first)
      redirect_to path, notice: ("Expected income saved." if changed), status: :see_other
    end

    private
      def amount_text
        fields = params[:expected_income]
        fields.is_a?(ActionController::Parameters) && fields[:amount].is_a?(String) ? fields[:amount] : nil
      end

      # [reference] an empty field and 0 are accepted and clear the note.
      # [engineering] A negative amount and text that is no amount are refused
      # with a message, and nothing is saved. Missing request data is not an
      # explicit blank submitted by the editor.
      def parse(text)
        return [ 0, nil ] if text.strip.empty?

        result = AssignedExpression.parse(text)
        return [ nil, result.error ] if result.error
        return [ nil, NEGATIVE_MESSAGE ] if result.milliunits.negative?

        [ result.milliunits, nil ]
      end

      # The editor reopens on the page it came from with the typed text and the message.
      def refuse(text, message)
        flash[:expected_income_error] = { "text" => text.first(100), "message" => "#{message.sub(/(?<![.!?])\z/, '.')} Nothing was changed." }
        # The redirect back is not a reload: the history stays, nothing was written.
        keep_undo_history_for(return_path.split("?", 2).first)
        redirect_to return_path, status: :see_other
      end

      # [engineering] Only a path inside this plan's own pages is followed.
      def return_path
        plan = users_budget_path(@budget.public_id)
        target = params[:return_to].to_s
        local = target.match?(%r{\A#{Regexp.escape(plan)}(?:[?/]|\z)}) && target.exclude?("\\") && target.exclude?("\n") && target.exclude?("\r")
        local ? target : plan
      end
  end
end
