# One loan's estimated interest and escrow in one calendar month (#436).
#
# The month rule: the live estimated-interest rows add up to the smaller of
# the month's estimated interest and the month's payments, or to zero once
# actual interest is recorded [inferred: YNAB computes it on the server, and
# deleting the only payment returns the loan to its old balance,
# fixtures/undocumented/transfers/delete/loan_payment2.json]. TransactionWriter
# restores it with settle! after a write; UndoHistory guards it with image.
# Which payment carries the interest is [engineering], [unverified] in YNAB.
class LoanMonth
  attr_reader :loan_id, :month

  def self.of(loan_id, date) = new(loan_id, date.beginning_of_month)

  def self.parse(key)
    id, month = key.split(":")
    new(id.to_i, Date.iso8601(month))
  end

  def initialize(loan_id, month)
    @loan_id = loan_id
    @month = month
  end

  def key = "#{loan_id}:#{month.iso8601}"

  # Read again each time: balances change under a write.
  def loan = Account.find(loan_id)

  def side_rows
    live.where(loan_kind: Account::LOAN_PAYMENT_SIDE_KINDS)
  end

  # The loan sides of the month's payments, earliest first.
  def loan_sides
    live.where(loan_kind: nil).where.not(transfer_account_id: nil).where("amount > 0")
      .includes(transfer_transaction: :account).order(:date, :id).select do |row|
        source = row.transfer_transaction
        source && !source.deleted && TransactionWriter::LOAN_PAYMENT_SOURCE_TYPES.include?(source.account.type)
      end
  end

  def interest_recorded? = live.exists?(loan_kind: "interest")

  def held = -side_rows.where(loan_kind: "interest_estimated").sum(:amount)

  def target(payments = loan_sides)
    return 0 if interest_recorded?

    [ loan.estimated_month_interest(month), payments.sum(&:amount) ].min
  end

  # Whether the month rule holds. A closed loan gets nothing new, so it may
  # hold less.
  def settled?
    loan.closed? ? held <= target : held == target
  end

  # How far the held rows are from the target, signed.
  def gap = held - target

  # An Undo or Redo may leave a month that was `before` off its target (a gap
  # of `before_gap`, holding `before_held`) as it is or nearer to it: settled,
  # or with a gap that did not grow, did not change sign, and with held
  # interest that did not fall. The target is limited by the month's payments,
  # so a smaller gap alone can come from a target that fell with the payments
  # while the interest was lost.
  def no_worse_than?(before_gap, before_held)
    return true if settled?

    now = gap
    now.abs <= before_gap.abs && now * before_gap >= 0 && held >= before_held
  end

  # What an Undo step guards: the live held-back rows, and what they were
  # worked out from. Cleared states are left out: they move no interest.
  # [engineering, #477] A second recorded Interest changes the basis even
  # though interest was already recorded. An older Boolean image does not
  # match the new basis, so replay checks the resulting month instead.
  def image
    {
      "rows" => side_rows.order(:id).to_h { |row| [ row.id.to_s, [ row.loan_kind, row.date.iso8601, row.amount ] ] },
      "basis" => { "payments" => loan_sides.to_h { |row| [ row.id.to_s, [ row.date.iso8601, row.amount ] ] },
                   "recorded_interest_ids" => live.where(loan_kind: "interest").order(:id).ids }
    }
  end

  # Old rows without a loan_request_id, and rows whose link names no live
  # payment, belong to the payment on their date when there is exactly one
  # [engineering]. Others stay as they are and count as held interest.
  def link_old_rows!
    rows = side_rows.order(:id).to_a
    return if rows.empty?

    unlinked, linked = rows.partition { |row| row.loan_request_id.blank? }
    live = live_payment_request_ids(linked.map { |row| payment_request_id(row) })
    unlinked += linked.reject { |row| live.include?(payment_request_id(row)) }
    return if unlinked.empty?

    by_date = loan_sides.group_by(&:date)
    unlinked.each do |row|
      payments = by_date[row.date]
      next unless payments&.one?

      source = payments.first.transfer_transaction
      source.update!(loan_request_id: SecureRandom.uuid) if source.loan_request_id.blank?
      row.update!(loan_request_id: loan.side_row_request_id(source.loan_request_id, row.loan_kind))
    end
  end

  # What has to change for the month rule to hold, as { loan side =>
  # { interest:, escrow: } } in positive milliunits, one entry per payment.
  # `written` is the id of the loan side of the payment this write derives
  # again; `written_held_rows` says whether it held rows on this loan before.
  def plan(written: nil, written_held_rows: false)
    account = loan
    payments = loan_sides
    rows = payments.to_h { |side| [ side, rows_of(side) ] }
    current = rows.transform_values { |list| sum_of(list, "interest_estimated") }
    interest = current.to_h { |side, amount| [ side, [ amount, side.amount ].min ] }
    recorded = interest_recorded?
    may_grow = ->(side) { !account.closed? || (side.id == written && written_held_rows) }

    if recorded
      interest.transform_values! { 0 }
    else
      unmatched = held - current.values.sum
      excess = unmatched + interest.values.sum - target(payments)
      payments.reverse_each do |side|
        break unless excess.positive?

        taken = [ interest[side], excess ].min
        interest[side] -= taken
        excess -= taken
      end
      payments.each do |side|
        break unless excess.negative?
        next unless may_grow.(side)

        given = [ side.amount - interest[side], -excess ].min
        interest[side] += given
        excess += given
      end
    end

    setting = account.escrow.to_i
    payments.to_h do |side|
      escrow = sum_of(rows[side], "escrow")
      room = side.amount - interest[side]
      if side.id == written
        escrow = recorded || !may_grow.(side) ? 0 : [ room, setting ].min
      elsif interest[side] != current[side]
        room_before = side.amount - current[side]
        # Escrow takes what interest leaves: it shrinks when interest needs
        # the room, and grows back only if the room was what limited it.
        if escrow >= room_before && !recorded && may_grow.(side)
          escrow = [ room, [ setting, escrow ].max ].min
        else
          escrow = [ escrow, room ].min
        end
      end
      [ side, { interest: interest[side], escrow: [ escrow, 0 ].max } ]
    end
  end

  def rows_of(side)
    account = loan
    [ side.transfer_transaction, side ].flat_map { |row| account.loan_payment_side_rows_for(row).where(date: month.all_month).order(:id).to_a }.uniq
  end

  private
    # The request id of the payment a linked row names: what stands before
    # "#<kind>" (Account#side_row_request_id).
    def payment_request_id(row)
      row.loan_request_id[/\A(.+)##{row.loan_kind}(?:#g\d+)?\z/m, 1]
    end

    # Which of these ids a live row on either side of a transfer with this
    # loan has. One query, however many payments the loan has.
    def live_payment_request_ids(ids)
      return Set.new if ids.compact.empty?

      rows = Transaction.not_deleted.where(loan_request_id: ids.compact.uniq, loan_kind: nil)
      rows.where(account_id: loan_id).where.not(transfer_account_id: nil).or(rows.where(transfer_account_id: loan_id))
        .pluck(:loan_request_id).to_set
    end

    def live = Transaction.not_deleted.where(account_id: loan_id, date: month.all_month)

    def sum_of(rows, kind) = -rows.select { |row| row.loan_kind == kind }.sum(&:amount)
    end
