module PayeesHelper
  # What the Category field shows when this payee text will be saved as a
  # transfer, or nil. `labels` maps each offered "To/From <account>" or
  # "Payment: <loan>" to that text, and `kept` is the row's own ordinary payee.
  # The page script decides the same way while the person types.
  def transfer_category_for(labels, text, kept)
    return if kept && text.to_s.strip == kept

    prefix, name = PayeeText.split_payee(text.to_s.strip)
    return if name.blank?

    labels.find do |label, _|
      label_prefix, label_name = PayeeText.split_payee(label)
      label_name&.downcase == name.downcase && (prefix == PayeeText::TRANSFER_PREFIX || label_prefix == prefix)
    end&.last
  end

  # Payee names offered in a payee field's suggestion list (#65 PAYEE-02):
  # the plan's payees that are not deleted, not hidden and not an account's
  # transfer payee (transfers are offered as "To/From" labels). A hidden payee
  # is left out; typing its exact name still uses it, as names are unique.
  def payee_suggestions(budget)
    budget.payees.not_deleted.where(transfer_account_id: nil, hidden: false).order(Arel.sql("LOWER(name)"), :id).pluck(:name)
  end
end
