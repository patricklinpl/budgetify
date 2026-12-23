class MonthCategory < ApplicationRecord
  belongs_to :category

  validates :month, presence: true
  validates :category_id, uniqueness: { scope: :month }

  class ActivityOutOfRange < ActiveModel::RangeError; end

  # Both ordinary rows and split lines contribute to these stored aggregates.
  # Check the integer sums before handing values to the database adapter.
  def apply_activity_delta!(delta, credit:)
    next_activity = activity.to_i + delta
    next_credit_activity = credit_activity.to_i + delta if credit
    unless Account::AMOUNT_RANGE.cover?(next_activity) && (!credit || Account::AMOUNT_RANGE.cover?(next_credit_activity))
      raise ActivityOutOfRange, "The transaction would put monthly category activity outside the supported amount range."
    end

    self.activity = next_activity
    self.credit_activity = next_credit_activity if credit
    save!
  end

  # Splits a negative month-end balance into its cash part (deducted from
  # next month's Ready to Assign) and its credit part (becomes credit-card
  # payment underfunding instead). The category's money covers its cash
  # spending first, so the shortfall is credit first, up to the month's net
  # card spending in the category; only the remainder is cash overspending
  # [reference: month_rollover/preview/mixed_overspending.json]. A shortfall
  # with no card spending behind it (e.g. money moved out) is all cash
  # [engineering]. Returns [cash, credit] (spec: MonthSummary.to_be_budgeted).
  def self.overspend_split(balance, credit_activity)
    overspend = -balance
    credit = [ overspend, [ -credit_activity.to_i, 0 ].max ].min
    [ overspend - credit, credit ]
  end

  # Assigning a month amount changes the category as far as YNAB delta
  # requests are concerned, so the category's knowledge is stamped from
  # the plan's knowledge counter (spec: last_knowledge_of_server).
  after_save :stamp_category_knowledge

  private
    def stamp_category_knowledge
      category.update_column(:knowledge, category.budget.next_knowledge!)
      # Cash activity and assignments can change how much credit spending
      # was funded, including on a different card or a later month.
      if Category.column_names.include?("payment_account_id")
        category.budget.categories.not_deleted.where.not(payment_account_id: nil).find_each do |payment|
          payment.update_column(:knowledge, category.budget.next_knowledge!)
        end
      end
    end
end
