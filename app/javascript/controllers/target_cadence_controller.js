import { Controller } from "@hotwired/stimulus"

// #58 TARGET-03: the target editor's Repeats choice. Weekly shows the
// required day-of-the-week select and relabels the amount; Monthly hides the
// select and disables it so it is not sent. The form controller re-checks
// Save after each switch (a required empty day keeps Save disabled).
export default class extends Controller {
  static targets = [ "weekly", "dayField", "day", "modeField" ]

  toggle() {
    const weekly = this.weeklyTarget.checked
    this.dayFieldTarget.hidden = !weekly
    if (this.hasModeFieldTarget) this.modeFieldTarget.hidden = weekly
    this.dayTarget.disabled = !weekly
    this.dayTarget.required = weekly
    const label = this.element.closest("form")?.querySelector("[data-target-cadence-label]")
    const refill = this.element.querySelector("input[name='target[mode]']:checked")?.value === "refill"
    if (label) label.textContent = weekly ? "Set aside every week" : (refill ? "Refill up to each month" : "Set aside every month")
    this.dayTarget.dispatchEvent(new Event("input", { bubbles: true }))
  }
}
