# Covers a category's overspending from another category (issue #57
# MONEY-04). The reference-tested vector is full deficit coverage only:
# the target's negative Available is brought to exactly 0 by moving that
# amount of Assigned from the source to the target, in one transaction,
# with one money movement row from the source to the target. Total
# Assigned, Ready to Assign and account balances do not change.
#
# Not covered by the audit (U), so refused instead of guessed: partial or
# arbitrary-amount moves (Move money, #408, is MoneyMove), a source with less
# Available than the deficit,
# payment categories as either side, hidden categories or groups as a source
# (not offered, and refused if posted), and months other than the current one.
class CoverOverspending
  # A refusal that states an amount is raised as sentence parts, the amount as
  # { "money" => text }, so the page can mark it for Hide Amounts.
  class Refused < StandardError
    attr_reader :parts

    def initialize(message = nil)
      @parts = Array(message)
      super(@parts.map { |part| part.is_a?(Hash) ? part["money"] : part }.join)
    end
  end

  def self.deficit(budget, category, month)
    balance = CategorySerializer.as_json(category, month: month)[:balance].to_i
    balance.negative? ? -balance : 0
  end

  def self.available(budget, category, month, funding: CreditCardFunding.new(budget))
    CategorySerializer.as_json(category, month: month, funding: funding)[:balance].to_i
  end

  # Categories that can cover `target`: another normal category whose
  # Available is at least the whole deficit.
  def self.sources(budget, target, month)
    needed = deficit(budget, target, month)
    return [] if needed.zero?

    eligible(budget).where.not(id: target.id).in_plan_order.select { |category| available(budget, category, month) >= needed }
  end

  def self.eligible(budget)
    budget.categories.not_deleted.where(internal: false, payment_account_id: nil, hidden: false).joins(:category_group).where(category_groups: { hidden: false, deleted: false }).includes(:category_group)
  end

  def self.cover!(budget:, target:, source:, month:, user:, expected_deficit:, history: nil)
    raise Refused, "Choose a different category to cover from." if source.nil? || source.id == target.id
    raise Refused, "The overspending changed. Review and try again." unless expected_deficit.is_a?(Integer)

    MoneyMove.write_transaction do
      # Lock both month rows' categories so concurrent moves cannot both use the same Available.
      Category.where(id: [ target.id, source.id ]).order(:id).lock.to_a
      # Either may have been deleted or hidden since the page was opened (#408).
      raise Refused, "Choose a different category to cover from." unless eligible(budget).exists?(id: source.id)
      # [engineering] A hidden overspent category can still be covered.
      raise Refused, "The category to cover was deleted." unless budget.categories.not_deleted.exists?(id: target.id)
      needed = deficit(budget, target, month)
      raise Refused, "#{target.name} is not overspent, so there is nothing to cover." if needed.zero?
      raise Refused, "The overspending changed. Review and try again." if needed != expected_deficit
      if available(budget, source, month) < needed
        raise Refused, [ "#{source.name} has only ", { "money" => budget.currency_format.format_milliunits(available(budget, source, month)) },
          " available, less than the whole overspending." ]
      end

      before = UndoSnapshot.assign_image([ source, target ], month)
      MoneyMove.write!(budget: budget, source: source, destination: target, month: month, amount: needed, user: user)
      MoneyMove.record!(history, :cover, before, UndoSnapshot.assign_image([ source, target ], month))
      needed
    end
  end
end
