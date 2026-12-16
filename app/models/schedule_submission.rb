# One submission of a form that creates a schedule: Add Transaction with a
# future date, and the new-schedule form (#406). The schedule's public id is
# built from the plan, the form's one-time submission_id and the submitted
# values, so the same request sent twice saves (and posts) once, while the same
# form sent again with a changed value is saved as its own schedule
# [engineering]. A request without a submission_id has no id and always saves.
class ScheduleSubmission
  ALREADY_SUBMITTED = "This form was already submitted. Nothing more was saved.".freeze

  attr_reader :public_id

  # `values` are the normalized form values: a Date, and amounts in milliunits.
  def initialize(budget, account, submission_id, date:, frequency:, payee:, category_id:, memo:, amounts:)
    return if submission_id.to_s.empty?

    values = [ account.public_id, date.iso8601, frequency, payee, category_id, memo, amounts[:inflow].to_i - amounts[:outflow].to_i ]
    digest = Digest::SHA256.hexdigest(values.to_json)
    # Scoped to the plan, so a sent id can never name another plan's schedule.
    @public_id = Digest::UUID.uuid_v5(Digest::UUID::OID_NAMESPACE, "#{budget.id}/#{submission_id}/#{digest}")
    @budget = budget
  end

  # The flash that answers a repeat of this submission, or nil if it is new.
  # Call it inside the database transaction that would save the schedule. A
  # deleted schedule (undone, deleted, or a one-time schedule that posted) is
  # never reported as saved.
  def repeat_flash(saved_notice)
    previous = public_id && @budget.scheduled_transactions.find_by(public_id: public_id)
    return unless previous

    previous.deleted ? { alert: ALREADY_SUBMITTED } : { notice: saved_notice }
  end
end
