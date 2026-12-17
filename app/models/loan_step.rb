# The loan months one write touched (#436): the image of each before anything
# in it changed, and the held-back rows the write created or changed, so that
# they join the write's Undo step.
class LoanStep
  KEY = "loanmonths".freeze

  # The loan months the rows of a step recorded without images are in. `live`
  # is the step's rows as the caller already loaded them. A step with no row
  # that has a transfer account or a loan_kind does no query.
  def self.months_of(budget, from, to, live)
    return [] unless live.values.any? { |row| row.loan_kind || row.transfer_account_id } ||
      [ from, to ].any? { |image| image["tx"].values.any? { |attrs| attrs && attrs["transfer_account_id"] } }

    loans = budget.accounts.where(type: Account::LOAN_TYPES).ids.to_set
    [ from, to ].flat_map do |image|
      image["tx"].filter_map do |id, attrs|
        kind = live[id.to_i]&.loan_kind
        next unless attrs && loans.include?(attrs["account_id"])
        next unless kind == "interest" || Account::LOAN_PAYMENT_SIDE_KINDS.include?(kind) || (kind.nil? && attrs["transfer_account_id"])

        LoanMonth.of(attrs["account_id"], Date.iso8601(attrs["date"]))
      end
    end.uniq(&:key)
  end

  def initialize(plan)
    @plan = plan
    @months = {}
    @rows = {}
    @created = []
  end

  # Call before the month's payments or rows change. With `link`, old rows
  # are linked on every call, so a payment moved earlier in a bulk write
  # leaves the rows of its date to the payment still there. Only
  # note_loan_months! links, before anything in the month changes: a link made
  # in the middle of a write is not part of an Undo step and would outlive it.
  # The image is taken once.
  def note(month, link: false)
    month.link_old_rows! if link
    return if @months.key?(month.key)

    @months[month.key] = month.image
    watch(month.side_rows.to_a)
  end

  def watch(rows)
    ids = rows.map(&:id) - @rows.keys - @created
    return if ids.empty?

    UndoSnapshot.take(@plan, UndoSnapshot::Ids.new(ids, []))["tx"].each { |id, attrs| @rows[id.to_i] = attrs }
  end

  def created(row)
    @created << row.id
  end

  # Adds the changed rows and the month images to a step's two snapshots. A
  # created row gets its before image from UndoSnapshot.blank_new_rows, so
  # this runs before that.
  def add_to!(before, after)
    return if @months.empty?

    now = UndoSnapshot.take(@plan, UndoSnapshot::Ids.new(@rows.keys | @created, []))["tx"]
    now.each do |id, attrs|
      old = @rows[id.to_i]
      next if old == attrs && !@created.include?(id.to_i)

      before["tx"][id] = old if old && !before["tx"].key?(id)
      after["tx"][id] = attrs
    end
    before[KEY] = @months
    after[KEY] = @months.keys.to_h { |key| [ key, LoanMonth.parse(key).image ] }
  end
end
