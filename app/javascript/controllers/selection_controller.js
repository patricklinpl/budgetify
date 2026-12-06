import { Controller } from "@hotwired/stimulus"

// Register row selection (#309). Shows a bottom bar with the selected count.
export default class extends Controller {
  static targets = [ "row", "all", "bar", "count", "exportLabel", "clearFlag", "flagItem" ]

  connect() { this.update() }

  toggleAll() {
    this.rowTargets.forEach((box) => { box.checked = this.allTarget.checked })
    this.update()
  }

  change() { this.update() }

  update() {
    const n = this.rowTargets.filter((box) => box.checked).length
    const label = `${n} ${n === 1 ? "Transaction" : "Transactions"}`
    this.countTarget.textContent = label
    this.exportLabelTarget.textContent = label
    this.barTarget.hidden = n === 0
    // The Flag menu offers Clear only when a selected row already has a flag.
    // The current flag shows a check mark when every selected row has the same flag.
    const colors = new Set(this.rowTargets.filter((box) => box.checked).map((box) => box.dataset.flagColor || ""))
    this.flagItemTargets.forEach((item) => item.setAttribute("aria-checked", String(colors.size === 1 && colors.has(item.dataset.flagColor))))
    if (this.hasClearFlagTarget) this.clearFlagTarget.hidden = !this.rowTargets.some((box) => box.checked && box.dataset.flagged === "true")
    this.allTarget.checked = n > 0 && n === this.rowTargets.length
    this.allTarget.indeterminate = n > 0 && n < this.rowTargets.length
  }
}
