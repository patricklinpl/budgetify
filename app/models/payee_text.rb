# The one reading of typed payee text (#402, #441), shared by the register, the
# schedule editor, the split editors, payee combine and renaming, and the payee
# suggestions. `transfer_payee_controller.js` reads the text the same way.
# [engineering]
module PayeeText
  TRANSFER_PREFIX = "To/From ".freeze
  # #402 [reference] a transfer to a loan is shown and offered as
  # "Payment: <loan name>". The stored transfer payee keeps its name, and
  # "To/From <loan name>" keeps working when typed or sent.
  PAYMENT_PREFIX = "Payment: ".freeze

  module_function

  # The prefix, in any letter case and with or without a space after it, and
  # the name that follows. nil without a prefix.
  def split_payee(text)
    prefix = [ TRANSFER_PREFIX, PAYMENT_PREFIX ].find { |candidate| text.downcase.start_with?(candidate.strip.downcase) }
    [ prefix, trim_name(text[prefix.strip.length..]) ] if prefix
  end

  # Without every kind of space at either end, a non-breaking one included.
  def trim_name(name)
    name.gsub(/\A[[:space:]]+|[[:space:]]+\z/, "")
  end

  def prefix(text) = split_payee(text)&.first

  def transfer?(text) = prefix(text) == TRANSFER_PREFIX

  def names_account?(account, text)
    name = split_payee(text)&.last
    name.present? && trim_name(account.name).downcase == name.downcase
  end
end
