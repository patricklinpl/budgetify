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

  def self.call!(budget, public_ids)
    ids = Array(public_ids).select { |id| id.is_a?(String) && id.present? }.uniq
    raise Invalid, EMPTY if ids.empty?

    # In SQLite this opens an immediate transaction before the eligibility read.
    # Recheck the submitted selection inside it, rather than trusting the list.
    Payee.transaction do
      selected = budget.payees.not_deleted.where(transfer_account_id: nil, public_id: ids).order(:id).lock.to_a
      raise Invalid, STALE if selected.size != ids.size
      raise Invalid, IN_USE if eligible(budget).where(id: selected.map(&:id)).count != selected.size

      selected.each { |payee| payee.update!(deleted: true) }
      selected.size
    end
  end
end
