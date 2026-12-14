module PayeesHelper
  # Payee names offered in a payee field's suggestion list (#65 PAYEE-02):
  # the plan's payees that are not deleted, not hidden and not an account's
  # transfer payee (transfers are offered as "To/From" labels). A hidden payee
  # is left out; typing its exact name still uses it, as names are unique.
  def payee_suggestions(budget)
    budget.payees.not_deleted.where(transfer_account_id: nil, hidden: false).order(Arel.sql("LOWER(name)"), :id).pluck(:name)
  end
end
