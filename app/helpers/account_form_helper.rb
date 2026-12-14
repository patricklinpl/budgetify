# Inline field errors for the account add and edit forms (#55 ACCT-VALID-01,
# #70 FRM-05). The controller keys each message by its input's DOM id. Each
# field wraps the shared field controller (#70), so the error span below is
# its error target: the server's message renders there next to the input,
# which points at it with aria-describedby and carries aria-invalid; a fresh
# client-side refusal (a fraction of a cent, letters) lands in the same span,
# and typing again clears it. The typed text is always kept.
module AccountFormHelper
  def account_field_class(id)
    field_errors.key?(id) ? "field field--invalid" : "field"
  end

  def account_field_invalid(id)
    tag.attributes("aria-invalid": "true") if field_errors.key?(id)
  end

  def account_field_error(id)
    tag.span(field_errors[id], class: "field__error", id: "#{id}-err", role: "alert",
      hidden: !field_errors.key?(id), data: { field_target: "error" })
  end
end
