# #59 VIEW-06: web notes are separate from money and plan history. The API
# reads them: a month's `note` in the months list and detail is this body, null
# when the month has none or it is blank (#453). Nothing in the API writes them
# [engineering]: the spec has no endpoint for it. A note change still moves the
# plan's knowledge, so a months delta returns the months (#426).
class PlanMonthNote < ApplicationRecord
  MAX_LENGTH = 5_000

  belongs_to :budget
end
