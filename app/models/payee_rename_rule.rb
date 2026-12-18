# A payee renaming rule (#417). [reference] fixtures/undocumented/payees/renaming_rule/:
# a payee has rules "Contains" or "Is" some text, and an imported payee that
# matches is renamed to that payee; the match ignores case.
#
# [engineering] Text is compared by NameCheck.key. "is" means equal keys,
# "contains" means the imported key includes the rule key. When several rules
# match: an "is" rule beats any "contains" rule, then the longest rule text,
# then the lowest rule id. Rules of hidden payees apply, rules of deleted
# payees never do. Transfer and deleted payees cannot have rules.
class PayeeRenameRule < ApplicationRecord
  OPERATORS = %w[contains is].freeze
  LABELS = { "contains" => "Contains", "is" => "Is" }.freeze
  MAX_TEXT_LENGTH = 500

  belongs_to :payee

  before_validation { self.text = text.to_s.strip }

  validates :operator, inclusion: { in: OPERATORS, message: "must be Contains or Is" }
  validates :text, presence: { message: "cannot be blank" }, length: { maximum: MAX_TEXT_LENGTH }
  validate :payee_can_have_rules
  validate :not_a_duplicate

  def key = NameCheck.key(text)

  def matches?(imported_key)
    return false if key.empty?

    operator == "is" ? imported_key == key : imported_key.include?(key)
  end

  # Finds the payee for imported text. Built once per import: it loads the
  # plan's rules and answers from memory.
  class Matcher
    def initialize(budget)
      rules = PayeeRenameRule.joins(:payee).where(payees: { budget_id: budget.id, deleted: false, transfer_account_id: nil }).includes(:payee).to_a
      @rules = rules.reject { |rule| rule.key.empty? }
        .sort_by { |rule| [ rule.operator == "is" ? 0 : 1, -rule.key.length, rule.id ] }
    end

    def payee_for(text)
      key = NameCheck.key(text)
      @rules.find { |rule| rule.matches?(key) }&.payee
    end
  end

  private
    def payee_can_have_rules
      return errors.add(:base, "Payee is missing") if payee.nil?

      errors.add(:base, "A deleted payee cannot have renaming rules") if payee.deleted
      errors.add(:base, "A transfer payee cannot have renaming rules") if payee.transfer_payee?
    end

    def not_a_duplicate
      return if payee.nil? || key.empty?

      others = PayeeRenameRule.where(payee_id: payee_id, operator: operator).where.not(id: id)
      errors.add(:base, "This renaming rule already exists") if others.pluck(:text).any? { |other| NameCheck.key(other) == key }
    end
end
