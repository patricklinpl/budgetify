# #59 VIEW-06: web notes are separate from money, plan history and API fields.
# A note change still moves the plan's knowledge, so a months delta returns the
# months (#426).
class PlanMonthNote < ApplicationRecord
  MAX_LENGTH = 5_000

  belongs_to :budget
end
