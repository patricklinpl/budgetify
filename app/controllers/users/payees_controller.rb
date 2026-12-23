module Users
  # Payees manager (#65). PAYEE-01: rename with an explicit Save button
  # ([engineering] the reference showed typing and then Done did not commit, and
  # the audit asks for a clear commit affordance, so each row is a form with a
  # Save button and Enter submits it too). PAYEE-02: Hide and Unhide; a hidden
  # payee moves to the Hidden Payees list, keeps its transactions and is left out
  # of payee suggestions. PAYEE-03: Combine the selected payees into one, with
  # Undo and Redo in the toolbar (PayeeCombine).
  # Transfer payees belong to their account and are not listed or editable. A
  # duplicate name (case-insensitive, within the plan) is rejected by the model
  # and nothing is written.
  class PayeesController < ApplicationController
    layout "app_shell"

    before_action :set_budget

    def index
      load_payees
    end

    def update
      payee = payees.find_by!(public_id: params[:public_id])
      name = params.dig(:payee, :name).to_s.strip
      payee.name = name
      payee.errors.add(:base, PayeeCombine::TRANSFER_NAME.delete_suffix(".")) if payee.name_changed? && PayeeCombine.transfer_like?(name)
      if payee.errors.none? && payee.valid?
        payee.save!
        redirect_to users_budget_payees_path(@budget.public_id), notice: "Payee renamed to #{payee.name}."
      else
        load_payees
        @error = { id: payee.public_id, text: name, message: "#{payee.errors.full_messages.to_sentence}." }
        render :index, status: :unprocessable_entity
      end
    end

    # [engineering] Hide and Unhide are not Undo steps: each is undone by the
    # other button, which stays next to the payee.
    def hide = set_hidden(true, "is hidden. It stays on its transactions and is no longer suggested.")
    def unhide = set_hidden(false, "is no longer hidden.")

    # PAYEE-02 [reference]: this preference survives reloading the manager.
    # This slice only changes suggestions in the new manual transaction form.
    def manual_category_suggestions
      payee = payees.find_by!(public_id: params[:public_id])
      mode = params[:mode]
      return head :unprocessable_entity unless %w[on off].include?(mode)

      enabled = mode == "on"
      payee.update!(manual_category_suggestions: enabled) if payee.manual_category_suggestions? != enabled
      redirect_to users_budget_payees_path(@budget.public_id, anchor: "payee-#{payee.public_id}"),
                  notice: "Category suggestions for new manual transactions are #{mode} for #{payee.name}."
    end

    def delete_unused
      count = UnusedPayeeCleanup.call!(@budget, params[:payee_ids], undo_history)
      announce_undo_notice
      keep_undo_history_for(users_budget_payees_path(@budget.public_id))
      redirect_to users_budget_payees_path(@budget.public_id), notice: "Deleted #{helpers.pluralize(count, 'unused payee')}."
    rescue UnusedPayeeCleanup::Invalid => e
      load_payees
      @cleanup_error = e.message
      render :index, status: :unprocessable_entity
    end

    def combine
      ids = Array(params[:payee_ids])
      name = params[:name].to_s
      combine = nil
      Transaction.transaction do
        combine = PayeeCombine.new(budget: @budget, payee_ids: ids, name: name).call!
        undo_history.record!(kind: :combine_payees, before: combine.before, after: combine.after)
      end
      announce_undo_notice
      keep_undo_history_for(users_budget_payees_path(@budget.public_id))
      redirect_to users_budget_payees_path(@budget.public_id), notice: combined_notice(combine)
    rescue PayeeCombine::Invalid => e
      load_payees
      @combine_error = { ids: ids.map(&:to_s), name: name.strip, message: e.message }
      render :index, status: :unprocessable_entity
    end

    private
      def set_budget
        @budget = Current.user.budgets.find_by!(public_id: params[:budget_public_id])
      end

      def payees = PayeeCombine.manageable(@budget)

      def set_hidden(hidden, outcome)
        payee = payees.find_by!(public_id: params[:public_id])
        payee.update!(hidden: hidden) unless payee.hidden == hidden
        redirect_to users_budget_payees_path(@budget.public_id), notice: "#{payee.name} #{outcome}"
      end

      def combined_notice(combine)
        count = combine.combined.size + 1
        "Combined #{count} payees into #{combine.kept.name}."
      end

      def load_payees
        all = payees.order(Arel.sql("LOWER(name)"), :id).to_a
        @payees, @hidden_payees = all.partition { |payee| !payee.hidden }
        defaults = ManualPayeeDefaults.new(@budget).category_ids
        categories = @budget.categories.not_deleted.where(id: defaults.values.compact, hidden: false, internal: false, payment_account_id: nil)
          .includes(:category_group).index_by(&:id)
        @default_categories = defaults.transform_values { |id| categories[id] }
        @unused_ids = UnusedPayeeCleanup.eligible(@budget).ids.to_set
        # Rows on the payee: transactions and the split lines of transactions
        # that are not deleted. It shows that hiding and combining keep them.
        live = @budget.transactions.not_deleted
        @counts = live.where(payee_id: all.map(&:id)).group(:payee_id).count
        SubTransaction.where(deleted: false, transaction_id: live.select(:id), payee_id: all.map(&:id)).group(:payee_id).count
          .each { |id, n| @counts[id] = @counts.fetch(id, 0) + n }
      end
  end
end
