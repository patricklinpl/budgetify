module PayeesHelper
  # What the Category field shows when this payee text will be saved as a
  # transfer, or nil. `labels` maps each offered "To/From <account>" or
  # "Payment: <loan>" to that text, and `kept` is the row's own ordinary payee.
  # The page script decides the same way while the person types.
  def transfer_category_for(labels, text, kept)
    return if kept && text.to_s.strip == kept

    prefix, name = PayeeText.split_payee(text.to_s.strip)
    return if name.blank?

    named = labels.select { |label, _| PayeeText.split_payee(label)&.last&.downcase == name.downcase }
    # A card and a loan can share a name: the label with the typed prefix wins,
    # and only then does "To/From" name a loan offered as "Payment:".
    match = named.find { |label, _| PayeeText.prefix(label) == prefix }
    match ||= named.first if prefix == PayeeText::TRANSFER_PREFIX
    match&.last
  end

  # Payee names offered in a payee field's suggestion list (#65 PAYEE-02):
  # the plan's payees that are not deleted, not hidden and not an account's
  # transfer payee (transfers are offered as "To/From" labels). A hidden payee
  # is left out; typing its exact name still uses it, as names are unique.
  def payee_suggestions(budget)
    budget.payees.not_deleted.where(transfer_account_id: nil, hidden: false).order(Arel.sql("LOWER(name)"), :id).pluck(:name)
  end
end
