# PAYEE-02. Only manual entry uses these suggestions. Keep file import separate.
class ManualPayeeDefaults
  def initialize(budget)
    @history = budget.transactions.not_deleted.where(transfer_account_id: nil, loan_kind: nil, opening_balance: false)
      .where.not(payee_id: nil)
  end

  # The manager shows the plan default. For entry keep the existing #60
  # safeguard: this account and the plan must agree, including on Save.
  def category_ids(account: nil, payee_id: nil)
    history = payee_id ? @history.where(payee_id: payee_id) : @history
    plan = defaults(history)
    return plan unless account

    local = defaults(history.where(account_id: account.id))
    plan.select { |id, category| category && local[id] == category }
  end

  private
    def defaults(scope)
      ranked = scope.select(:id, :payee_id, :category_id,
        Arel.sql("ROW_NUMBER() OVER (PARTITION BY payee_id ORDER BY date DESC, created_at DESC, id DESC) AS usage_rank"))
      rows = Transaction.from(ranked, :transactions).where(usage_rank: 1..3).order(:usage_rank)
        .pluck(:payee_id, :category_id, Arel.sql("EXISTS (SELECT 1 FROM sub_transactions WHERE transaction_id = transactions.id AND deleted = FALSE)"))
      rows.group_by(&:first).transform_values do |recent|
        # [reference] An uncategorized purchase while suggestions are off
        # leaves Vacation available after re-enabling. A split isn't blank.
        # [engineering] Preserve latest-category behavior for mixed history
        # until the audit establishes a tie rule. Never guess across a split.
        latest = recent.first[1]
        next latest if latest || recent.any? { |_, _, split| split == 1 }

        categories = recent.filter_map { |_, category, _| category }.uniq
        categories.first if categories.one?
      end
    end
end
