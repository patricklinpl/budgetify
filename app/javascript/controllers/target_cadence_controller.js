import { Controller } from "@hotwired/stimulus"

// #58: weekly needs a weekday; repeating by date needs a date and interval.
// Only the active mode's fields are submitted or included in form validation.
export default class extends Controller {
  static targets = [ "weekly", "dayField", "day", "modeField", "dated", "oneTime", "datedFields", "date", "repeatFields", "interval" ]

  toggle() {
    const weekly = this.weeklyTarget.checked
    const repeating = this.datedTarget.checked
    const dated = repeating || this.oneTimeTarget.checked
    this.dayFieldTarget.hidden = !weekly
    this.dayTarget.disabled = !weekly
    this.dayTarget.required = weekly
    this.datedFieldsTarget.hidden = !dated
    this.datedFieldsTarget.disabled = !dated
    this.dateTarget.disabled = !dated
    this.repeatFieldsTarget.hidden = !repeating
    this.intervalTarget.disabled = !repeating
    this.modeFieldTarget.hidden = weekly || dated
    this.modeFieldTarget.disabled = weekly || dated
    const label = this.element.closest("form")?.querySelector("[data-target-cadence-label]")
    const refill = this.element.querySelector("input[name='target[mode]']:checked")?.value === "refill"
    if (label) label.textContent = weekly ? "Set aside every week" : (dated ? (repeating ? "Refill up to" : "Fill up to") : (refill ? "Refill up to each month" : "Set aside every month"))
    this.dayTarget.dispatchEvent(new Event("input", { bubbles: true }))
  }
}
