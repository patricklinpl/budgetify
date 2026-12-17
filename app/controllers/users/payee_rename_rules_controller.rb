module Users
  # Payee renaming rules (#417). [reference] fixtures/undocumented/payees/renaming_rule/:
  # a rule is saved when it is added, changing Contains to Is saves with no
  # Save step, and removing a rule takes effect at once with no confirmation.
  # [engineering] Each of the three is one Undo step (kind payee_rule). A
  # rejected rule writes nothing and shows its message inline in the payee's
  # Renaming section.
  class PayeeRenameRulesController < ApplicationController
    layout "app_shell"

    before_action :set_budget
    before_action :set_payee

    def create
      rule = @payee.rename_rules.build(rule_params)
      save_rule(rule, before: nil, notice: "Renaming rule added to #{@payee.name}.")
    end

    def update
      rule = @payee.rename_rules.find(params[:id])
      before = UndoPayeeRule.image_of(rule)
      rule.assign_attributes(rule_params)
      save_rule(rule, before: before, notice: "Renaming rule changed for #{@payee.name}.")
    end

    def destroy
      rule = @payee.rename_rules.find(params[:id])
      before = UndoPayeeRule.image_of(rule)
      PayeeRenameRule.transaction do
        rule.destroy!
        record(before, UndoPayeeRule.absent_image(rule.id))
      end
      done("Renaming rule removed from #{@payee.name}.")
    end

    private
      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end

      def set_payee
        @payee = PayeeCombine.manageable(@budget).find_by!(public_id: params[:payee_public_id])
      end

      def rule_params
        params.fetch(:rename_rule, {}).permit(:operator, :text)
      end

      def save_rule(rule, before:, notice:)
        PayeeRenameRule.transaction do
          if rule.save
            record(before || UndoPayeeRule.absent_image(rule.id), UndoPayeeRule.image_of(rule))
            done(notice)
          else
            flash[:rule_error] = { "payee" => @payee.public_id, "rule" => rule.id, "operator" => rule.operator, "text" => rule.text.to_s.first(PayeeRenameRule::MAX_TEXT_LENGTH),
                                   "message" => "#{rule.errors.full_messages.to_sentence}." }
            # A rejected rule keeps the Undo history of the earlier steps.
            keep_undo_history_for(users_budget_payees_path(@budget.public_id))
            redirect_to users_budget_payees_path(@budget.public_id, anchor: "payee-#{@payee.public_id}"), status: :see_other
          end
        end
      end

      def record(before, after)
        undo_history.record!(kind: :payee_rule, before: before, after: after)
        announce_undo_notice
        keep_undo_history_for(users_budget_payees_path(@budget.public_id))
      end

      def done(notice)
        redirect_to users_budget_payees_path(@budget.public_id, anchor: "payee-#{@payee.public_id}"), notice: notice, status: :see_other
      end
  end
end
