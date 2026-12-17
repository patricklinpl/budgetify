# Moves a chosen amount of Assigned between categories, or from a category to
# Ready to Assign (issue #408). Total Assigned between categories, account
# balances and activity do not change; only Assigned and the money movement
# ledger do.
#
# [reference] fixtures/undocumented/assignments/move_money/move_between_categories.json:
# Groceries 100.00 moves 30.00 to Dining out: 70.00 and 30.00, Ready to Assign
# unchanged, one movement from the source to the destination. cancel.json:
# Cancel changes nothing.
# [engineering] Moving from Ready to Assign is typing an Assigned amount, so
# this model has no such direction. A payment category as a source was not
# recorded and stays refused [unverified]. Moving more than the source's
# Available is refused with the available amount in the message, the rule
# Cover uses; zero, negative and unreadable amounts are refused. Current
# month only.
class MoneyMove
  Refused = CoverOverspending::Refused
  READY_TO_ASSIGN = :ready_to_assign
  MONTH_CHANGED = "The month changed. Review and try again.".freeze

  SOURCE_REFUSED = "Choose a category to move from.".freeze

  # Whether money can be moved from this category: the ones Cover can use.
  def self.source?(budget, category) = CoverOverspending.eligible(budget).exists?(id: category.id)

  # The categories a move can go to, in plan order: live, visible,
  # non-internal, payment categories included. The source is left out.
  def self.destinations(budget, source = nil)
    scope = budget.categories.not_deleted.where(internal: false, hidden: false)
      .joins(:category_group).where(category_groups: { hidden: false, deleted: false, internal: false })
      .includes(:category_group).order("category_groups.position, category_groups.id, categories.position, categories.id")
    source ? scope.where.not(id: source.id) : scope
  end

  # Typed amount text to milliunits, as the Assigned field reads it.
  def self.parse_amount(text)
    parsed = AssignedExpression.parse(text)
    raise Refused, parsed.error if parsed.error
    raise Refused, "Enter an amount greater than zero." unless parsed.milliunits.positive?

    parsed.milliunits
  end

  def self.move!(budget:, source:, destination:, month:, amount:, user:, history: nil)
    raise Refused, MONTH_CHANGED unless month == Date.current.beginning_of_month
    raise Refused, SOURCE_REFUSED if source.nil?
    raise Refused, "Choose where to move the money." if destination.nil?
    ready = destination == READY_TO_ASSIGN
    raise Refused, "Choose a different category to move to." if !ready && destination.id == source.id
    raise Refused, "Enter an amount greater than zero." unless amount.is_a?(Integer) && amount.positive?

    write_transaction do
      # Lock both categories so a concurrent move waits (a no-op on SQLite, whose
      # write transaction is already exclusive).
      Category.where(id: [ source.id, (destination.id unless ready) ].compact).order(:id).lock.to_a
      # Checked here, not before: either category may have been deleted or
      # hidden since the caller looked it up.
      raise Refused, SOURCE_REFUSED unless source?(budget, source)
      raise Refused, "Choose where to move the money." unless ready || destinations(budget, source).exists?(id: destination.id)
      available = CoverOverspending.available(budget, source, month)
      if available < amount
        raise Refused, [ "#{source.name} has only ", { "money" => budget.currency_format.format_milliunits(available) }, " available, less than the amount to move." ]
      end

      images = [ source, (destination unless ready) ].compact
      before = UndoSnapshot.assign_image(images, month)
      write!(budget: budget, source: source, destination: ready ? nil : destination, month: month, amount: amount, user: user)
      record!(history, :move, before, UndoSnapshot.assign_image(images, month))
      amount
    end
  end

  # The one shared write: lowers the source's Assigned and raises the
  # destination's by `amount`, with one movement from source to destination.
  # A nil destination is Ready to Assign: a movement to no category (what
  # MonthAssignment writes for a decrease). The caller holds the transaction
  # (write_transaction) and has checked the rules.
  def self.write!(budget:, source:, destination:, month:, amount:, user:)
    if destination.nil?
      saved = MonthAssignment.set!(budget: budget, category: source, month: month, amount: source.month_category_for(month).budgeted.to_i - amount, user: user)
      raise Refused, "#{saved.errors.full_messages.to_sentence}." if saved.errors.any?

      return
    end

    from = source.month_category_for(month)
    to = destination.month_category_for(month)
    from.budgeted = from.budgeted.to_i - amount
    to.budgeted = to.budgeted.to_i + amount
    from.save!
    to.save!
    group = budget.money_movement_groups.create!(group_created_at: Time.current, month: month, performed_by_user: user)
    budget.money_movements.create!(
      money_movement_group: group, month: month, moved_at: Time.current, performed_by_user: user,
      from_category: source, to_category: destination, amount: amount
    )
  rescue ActiveModel::RangeError
    raise Refused, "That amount is too large."
  end

  # [engineering] The check and the writes are one transaction. Rails' SQLite
  # adapter opens it with BEGIN IMMEDIATE, taking the write lock first, and the
  # reads skip the query cache, for the reason written in MonthAssignment.set!:
  # two moves at once never take the same money twice.
  def self.write_transaction(&block)
    MonthCategory.transaction { MonthCategory.uncached(&block) }
  end

  # A typed Assigned amount, with its Undo step recorded in the same
  # transaction. [unverified] the recording does not show Undo for this. An
  # amount that does not change records no step and keeps the Redo steps.
  def self.assign!(budget:, category:, month:, amount:, user:, history: nil)
    write_transaction do
      before = UndoSnapshot.assign_image([ category ], month)
      saved = MonthAssignment.set!(budget: budget, category: category, month: month, amount: amount, user: user)
      after = UndoSnapshot.assign_image([ category ], month)
      record!(history, :assign, before, after) if saved.errors.empty? && before != after
      saved
    end
  rescue ActiveModel::RangeError
    raise Refused, "That amount is too large."
  end

  def self.record!(history, kind, before, after)
    return if history.nil? || before == after

    history.record!(kind: kind, before: { "tx" => {}, "sub" => {}, "assign" => before["assign"] }, after: { "tx" => {}, "sub" => {}, "assign" => after["assign"] })
  end
end
