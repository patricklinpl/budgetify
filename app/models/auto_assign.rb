# Whole-plan Auto-Assign for the current month: Underfunded, Reset Available
# Amounts and Reset Assigned Amounts. Each one is previewed first and then
# applied as one database transaction and one Undo step. Every change is an
# assignment (MonthAssignment), never a transaction: account balances and
# Activity do not change.
#
# [reference] Observed in the reference test plan with synthetic-looking
# figures (RTA 90; Rent/Mortgage overspent 15 with a monthly 50 target; Dining
# out overspent 5, no target; Groceries weekly 10; Transportation weekly 120;
# Utilities 200 by next month; a card payment category 15 short):
# - Underfunded with nothing selected shows a preview and changes nothing until
#   confirmed. With RTA 90 it listed Rent +50 and Dining +5 (overspent
#   categories first), Groceries +10, then Transportation +25 (partly funded,
#   because the money ran out). The same money covers an overspend and the
#   target: Rent went from assigned 0 / available -15 to assigned 50 / available 35.
# - Reset Available Amounts sets every listed category's Available to 0 by
#   changing Assigned by minus its Available, so an overspent category goes up
#   (Rent +15, Dining +5) and a category with money goes down (after funding:
#   Rent -35, Groceries -10, Transportation -25). Rows already at 0 are not listed.
# - Reset Assigned Amounts sets Assigned to 0 for every category that has some
#   (Rent -15, Dining -5 after the reset above), back to the starting figures.
# - YNAB's Auto-Assign help says that with no category selected the options leave
#   out hidden categories.
#
# [engineering] What was not observed is left out or refused, not guessed:
# - Targets: monthly, weekly and dated set-aside targets are funded (see
#   MonthlyTarget.auto_need). A category with any other kind of target is not
#   funded and is counted in the preview. Card payment categories are not touched by either reset.
#
# [reference] Credit card payment underfunding, observed in the reference test
# plan (card balance -15 with its payment category at Available 0): the
# Underfunded total included the 15 (285 for the categories + 15 = 300), and the
# preview funded the card payment category (listed under "Credit Card Payments")
# by 15 once Ready to Assign reached 310. At Ready to Assign 90 and 200 the card
# was not listed: the money ran out first, so the card payment is funded after
# the overspent categories and the targets, not before them.
# [engineering] The card's need is what is owed on it minus its payment
# category's Available, never below 0 (the same shortfall the grid shows as
# underfunded). Only open credit accounts with a visible payment category count.
# A card only part covered is funded partly, like any other category; the
# partial amount was not observed.
# - A category that is both overspent and has a monthly target needs the larger
#   of the two amounts (the observed Rent case: target 50 above overspend 15).
# - Order: overspent categories first, then monthly and weekly targets, then dated ones, each in plan order
#   (group, then category, as the grid shows them), until Ready to Assign is gone.
# - Selecting categories first is not built; this is the whole plan, not
#   including hidden categories or categories in hidden groups.
# - The confirm carries a digest of the previewed lines; if anything changed
#   in between, nothing is written.
class AutoAssign
  class Refused < StandardError; end

  KINDS = %w[underfunded reset_available reset_assigned].freeze
  STALE = "Nothing was changed: the plan changed after the preview. Review it and try again.".freeze

  Line = Struct.new(:category, :group_name, :delta, :assigned, :partial, keyword_init: true)
  Plan = Struct.new(:kind, :month, :lines, :needed, :ready, :skipped, :digest, keyword_init: true) do
    def partial_count = lines.count(&:partial)
    def full_count = lines.size - partial_count
  end

  def self.build(budget, kind, month: Date.current.beginning_of_month)
    raise Refused, "Choose Underfunded, Reset Available Amounts or Reset Assigned Amounts." unless KINDS.include?(kind)

    rows = rows_for(budget, month)
    ready = MonthSerializer.new(budget, month).as_json.fetch(:to_be_budgeted).to_i
    needed = 0
    skipped = 0
    lines = case kind
    when "underfunded"
      needs = underfunded_needs(rows, month) + payment_needs(budget, month)
      needed = needs.sum { |row, amount| amount }
      skipped = rows.count { |row| MonthlyTarget.any?(row[:category]) && !MonthlyTarget.auto_assignable?(row[:category]) }
      fund(needs, ready)
    when "reset_available"
      rows.reject { |row| row[:available].zero? }.map { |row| line(row, -row[:available]) }
    else
      rows.reject { |row| row[:assigned].zero? }.map { |row| line(row, -row[:assigned]) }
    end
    plan = Plan.new(kind: kind, month: month, lines: lines, needed: needed, ready: ready, skipped: skipped)
    plan.digest = Digest::SHA256.hexdigest([ kind, month.iso8601, ready, lines.map { |l| [ l.category.id, l.delta, l.assigned ] } ].to_json)
    plan
  end

  # `grid` is an optional PlanGrid.build result (hidden rows included) so the
  # plan page reuses the figures it already computed instead of reading every
  # category again; the same rows are left out as in rows_for.
  def self.underfunded_total(budget, month: Date.current.beginning_of_month, grid: nil)
    needs = if grid
      underfunded_grid_needs(grid, month)
    else
      underfunded_needs(rows_for(budget, month), month) + payment_needs(budget, month)
    end
    needs.sum { |_, amount| amount }
  end

  # #59 VIEW-FILTER-01: a view shows membership, independent of how much
  # Ready to Assign could actually fund. Reuse the same known needs as the
  # summary; do not trigger assigning money or add unmodeled scheduled needs.
  def self.underfunded_category_ids(grid, month:)
    underfunded_grid_needs(grid, month).map { |row, _| row.fetch(:category).id }
  end

  def self.underfunded_grid_needs(grid, month)
    underfunded_needs(rows_from_grid(grid), month) + payment_needs_from_grid(grid)
  end

  def self.rows_from_grid(grid)
    grid.reject { |entry| entry[:group].hidden || entry[:group].internal }.flat_map do |entry|
      entry[:rows].reject { |r| r[:category].hidden || r[:category].internal || r[:category].payment_account_id }
        .map { |r| { category: r[:category], group_name: entry[:group].name, assigned: r[:assigned].to_i, available: r[:available].to_i } }
    end
  end

  def self.payment_needs_from_grid(grid)
    grid.reject { |entry| entry[:group].hidden || entry[:group].internal }.flat_map do |entry|
      entry[:rows].select { |r| r[:category].payment_account_id && !r[:category].hidden && !r[:category].internal }.filter_map do |r|
        need = card_shortfall(r[:category], r[:available].to_i)
        next unless need.positive?

        [ { category: r[:category], group_name: entry[:group].name, assigned: r[:assigned].to_i, available: r[:available].to_i }, need ]
      end
    end
  end

  # Visible card payment categories that are short, in plan order, as the same
  # [row, amount] pairs as the other needs.
  def self.payment_needs(budget, month)
    groups = budget.category_groups.not_deleted.where(internal: false, hidden: false).order(:id)
    funding = CreditCardFunding.new(budget)
    groups.flat_map do |group|
      group.categories.not_deleted.where(internal: false, hidden: false).where.not(payment_account_id: nil).order(:id).filter_map do |category|
        data = CategorySerializer.as_json(category, month: month, funding: funding)
        need = card_shortfall(category, data[:balance].to_i)
        next unless need.positive?

        [ { category: category, group_name: group.name, assigned: data[:budgeted].to_i, available: data[:balance].to_i }, need ]
      end
    end
  end

  # What is owed on the card minus what its payment category holds.
  def self.card_shortfall(category, available)
    account = category.payment_account
    return 0 if account.nil? || account.deleted || account.closed || !Account::CREDIT_TYPES.include?(account.type)

    [ -account.balance.to_i - available, 0 ].max
  end

  def self.apply!(budget:, kind:, user:, expected_digest:, history: nil, month: Date.current.beginning_of_month)
    raise Refused, STALE if expected_digest.to_s.empty?

    budget.transaction do
      ids = rows_for(budget, month).map { |row| row[:category].id } + payment_needs(budget, month).map { |row, _| row[:category].id }
      Category.where(id: ids).order(:id).lock.to_a
      plan = build(budget, kind, month: month)
      raise Refused, STALE unless ActiveSupport::SecurityUtils.secure_compare(plan.digest, expected_digest.to_s)
      raise Refused, "There is nothing to change." if plan.lines.empty?

      before = images(plan.lines, month)
      plan.lines.each do |l|
        saved = MonthAssignment.set!(budget: budget, category: l.category, month: month, amount: l.assigned + l.delta, user: user)
        raise Refused, saved.errors.full_messages.to_sentence if saved.errors.any?
      end
      after = images(plan.lines, month)
      history&.record!(kind: kind, before: { "tx" => {}, "sub" => {}, "reset" => before }, after: { "tx" => {}, "sub" => {}, "reset" => after })
      plan
    end
  end

  def self.rows_for(budget, month)
    groups = budget.category_groups.not_deleted.where(internal: false, hidden: false).order(:id)
    groups.flat_map do |group|
      group.categories.not_deleted.where(internal: false, hidden: false, payment_account_id: nil).order(:id).map do |category|
        data = CategorySerializer.as_json(category, month: month)
        { category: category, group_name: group.name, assigned: data[:budgeted].to_i, available: data[:balance].to_i }
      end
    end
  end

  # Overspent categories first, then categories with a monthly target still to
  # assign, each in plan order. An overspent category with a monthly target
  # needs the larger of the overspend and the target remainder.
  def self.underfunded_needs(rows, month)
    over = rows.select { |row| row[:available].negative? }.map { |row| [ row, [ -row[:available], MonthlyTarget.auto_need(row[:category], month) ].max ] }
    targets = rows.reject { |row| row[:available].negative? }.map { |row| [ row, MonthlyTarget.auto_need(row[:category], month) ] }.select { |_, amount| amount.positive? }
    # [reference] The weekly Groceries and Transportation were funded before the
    # dated Utilities although Utilities comes first in the plan, so dated targets go last.
    targets = targets.partition { |row, _| !MonthlyTarget.dated?(row[:category]) }.flatten(1)
    over + targets
  end

  def self.fund(needs, ready)
    left = ready
    lines = []
    needs.each do |row, amount|
      break if left <= 0

      give = [ amount, left ].min
      left -= give
      lines << line(row, give, partial: give < amount)
    end
    lines
  end

  def self.line(row, delta, partial: false)
    Line.new(category: row[:category], group_name: row[:group_name], delta: delta, assigned: row[:assigned], partial: partial)
  end

  def self.images(lines, month)
    cats = lines.each_with_object({}) { |l, all| all.merge!(UndoSnapshot.reset_image(l.category, month)["cat"]) }
    { "month" => month.iso8601, "cat" => cats }
  end
  private_class_method :underfunded_grid_needs, :rows_from_grid, :rows_for, :underfunded_needs, :payment_needs_from_grid, :payment_needs, :card_shortfall, :fund, :line, :images
end
