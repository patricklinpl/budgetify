# #442 [engineering] Amounts and the totals kept from them (account balances,
# monthly category activity) are signed 64-bit columns. Every write that moves
# a stored total takes this one check before it assigns the new value, so an
# amount near the limit is refused with a message instead of failing in the
# database adapter. This is Budgetify's own limit, not a YNAB-documented one.
#
# The refusal is a TransactionWriter::OutOfRange, an Invalid, so each caller
# that already shows Invalid as a message (the API's 400 envelope, the browser
# forms, the account balance adjustment's Blocked) shows this one, after its
# write transaction rolls back.
module AmountRange
  # What a signed 64-bit amount column holds.
  RANGE = (-(2**63)..(2**63 - 1))

  ACCOUNT_BALANCE = "The transaction would put an account balance outside the supported amount range.".freeze
  CATEGORY_ACTIVITY = "The transaction would put monthly category activity outside the supported amount range.".freeze
  CATEGORY_MONTH = "Deleting would put a month's category amounts outside the supported amount range.".freeze

  def self.check!(*totals, message:)
    raise TransactionWriter::OutOfRange, message unless totals.all? { |total| RANGE.cover?(total) }
  end
end
