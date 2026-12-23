# #417: an unused ordinary payee can be removed from the manager. This only
# writes payee tombstones; existing transaction and location history stays put.
class UnusedPayeeCleanup
  class Invalid < StandardError; end

  IN_USE = "No payees were deleted. Select only payees without transactions, schedules, or saved locations.".freeze
  STALE = "No payees were deleted. The payee selection is no longer available.".freeze
  EMPTY = "Select at least one unused payee to delete.".freeze

  def self.eligible(budget)
    ordinary = budget.payees.not_deleted.where(transfer_account_id: nil)
    posted = budget.transactions.not_deleted
    scheduled = budget.scheduled_transactions.not_deleted
    scopes = [ posted, SubTransaction.not_deleted.where(transaction_id: posted.select(:id)),
      scheduled, ScheduledSubTransaction.not_deleted.where(scheduled_transaction_id: scheduled.select(:id)),
      PayeeLocation.not_deleted.where(payee_id: ordinary.select(:id)) ]
    scopes.reduce(ordinary) do |scope, references|
      scope.where.not(id: references.where.not(payee_id: nil).select(:payee_id))
    end
  end

  def self.call!(budget, public_ids, history)
    ids = Array(public_ids).select { |id| id.is_a?(String) && id.present? }.uniq
    raise Invalid, EMPTY if ids.empty?

    # In SQLite this opens an immediate transaction before the eligibility read.
    # Recheck the submitted selection inside it, rather than trusting the list.
    Payee.transaction do
      selected = budget.payees.not_deleted.where(transfer_account_id: nil, public_id: ids).order(:id).lock.to_a
      raise Invalid, STALE if selected.size != ids.size
      raise Invalid, IN_USE if eligible(budget).where(id: selected.map(&:id)).count != selected.size

      before = { ids: selected.map(&:id), fingerprint: fingerprint(selected) }
      selected.each { |payee| payee.update!(deleted: true) }
      history.record!(kind: :delete_payees, before: before, after: {})
      selected.size
    end
  end

  # Cleanup keeps the rules attached to the tombstones. Refuse the entire
  # step if another tab changed a payee, added a rule or reused a name.
  def self.replay!(budget, step, undone:)
    Payee.transaction do
      ids = step.before.fetch("ids")
      selected = budget.payees.where(id: ids, deleted: undone, transfer_account_id: nil).order(:id).lock.to_a
      unless selected.size == ids.size && fingerprint(selected) == step.before.fetch("fingerprint") &&
          (undone || eligible(budget).where(id: ids).count == ids.size)
        raise UndoHistory::Refused, "Nothing was changed because the selected payees changed or are in use."
      end

      selected.each do |payee|
        payee.restored_with = ids if undone
        payee.update!(deleted: !undone)
      end
      step.update!(undone: undone)
    end
  rescue ActiveRecord::RecordInvalid
    raise UndoHistory::Refused, "Nothing was changed because a payee name is now in use."
  end

  def self.fingerprint(selected)
    payees = selected.map { |payee| payee.attributes.except("deleted", "knowledge", "updated_at") }
    rules = PayeeRenameRule.where(payee_id: selected.map(&:id)).order(:id).pluck(:id, :payee_id, :operator, :text)
    Digest::SHA256.hexdigest(JSON.generate([ payees, rules ]))
  end
end
