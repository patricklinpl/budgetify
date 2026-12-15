# #59 VIEW-06: web notes are separate from money, plan history and API fields.
class PlanMonthNote < ApplicationRecord
  MAX_LENGTH = 5_000

  belongs_to :budget
end
