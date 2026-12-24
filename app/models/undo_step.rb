class UndoStep < ApplicationRecord
  belongs_to :budget
  belongs_to :user

  KINDS = %w[create edit delete create_scheduled edit_scheduled delete_scheduled split_scheduled enter reset import underfunded reset_available reset_assigned reconcile target target_snooze combine_payees category_group_move assign move cover bulk_memo bulk_clear bulk_flag bulk_categorize bulk_duplicate bulk_delete expected_income bulk_approve bulk_reject match unmatch payee_rule delete_payees delete_category].freeze
  validates :kind, inclusion: { in: KINDS }

  STALE_AFTER = 1.day
  PURGE_BATCH = 500

  # Spec revision 3: stale sessions are purged by age. Bounded: at most one
  # batch per call, so a page load never runs an unbounded delete.
  def self.purge_stale!(now: Time.current)
    ids = where(created_at: ...(now - STALE_AFTER)).limit(PURGE_BATCH).pluck(:id)
    where(id: ids).delete_all
  end

  def before = JSON.parse(before_json)
  def after = JSON.parse(after_json)
end
