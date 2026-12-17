# The loan months one write touched (#436): the image of each before anything
# in it changed, and the held-back rows the write created or changed, so that
# they join the write's Undo step.
class LoanStep
  KEY = "loanmonths".freeze

  # The loan months the rows of a step recorded without images are in.
  def self.months_of(budget, from, to)
    loans = budget.accounts.where(type: Account::LOAN_TYPES).ids.to_set
    rows = budget.transactions.where(id: from["tx"].keys.map(&:to_i)).index_by(&:id)
    [ from, to ].flat_map do |image|
      image["tx"].filter_map do |id, attrs|
        kind = rows[id.to_i]&.loan_kind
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

  # Call before the month's payments or rows change. Old rows are linked on
  # every call, so a payment moved earlier in a bulk write leaves the rows of
  # its date to the payment still there; the image is taken once.
  def note(month)
    month.link_old_rows!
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
