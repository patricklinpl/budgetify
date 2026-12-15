# Account reconciliation headline (#63 REC-06). [reference, 2026-11-23 and
# 2026-12-05] the account header reads "Not Yet Reconciled" or "Reconciled a
# few seconds ago", "Reconciled a minute ago", "Reconciled 4 days ago", with a
# lock icon, and the wording moves with the clock. [engineering] the
# thresholds between the observed phrases are not captured; these follow the
# common relative-time scale those phrases come from. The same scale runs in
# app/javascript/controllers/relative_time_controller.js, which refreshes it.
module ReconciliationHelper
  def reconciled_ago_words(time, now: Time.current)
    seconds = (now - time).to_f.clamp(0, Float::INFINITY)
    minutes = (seconds / 60).round
    hours = (seconds / 3600).round
    days = (seconds / 86_400).round
    months = (seconds / 86_400 / 30.4375).round
    years = (seconds / 86_400 / 365.25).round
    if seconds < 45 then "a few seconds"
    elsif seconds < 90 then "a minute"
    elsif minutes < 45 then "#{minutes} minutes"
    elsif minutes < 90 then "an hour"
    elsif hours < 22 then "#{hours} hours"
    elsif hours < 36 then "a day"
    elsif days < 26 then "#{days} days"
    elsif days < 45 then "a month"
    elsif days < 320 then "#{[ months, 2 ].max} months"
    elsif days < 548 then "a year"
    else "#{[ years, 2 ].max} years"
    end
  end

  def reconciled_status_text(account, now: Time.current)
    return "Not Yet Reconciled" if account.last_reconciled_at.nil?

    "Reconciled #{reconciled_ago_words(account.last_reconciled_at, now: now)} ago"
  end
end
