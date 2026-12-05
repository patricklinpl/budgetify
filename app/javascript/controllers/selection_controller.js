import { Controller } from "@hotwired/stimulus"

// Register row selection (#309). Shows a bottom bar with the selected count.
export default class extends Controller {
  static targets = [ "row", "all", "bar", "count", "exportLabel" ]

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
    this.allTarget.checked = n > 0 && n === this.rowTargets.length
    this.allTarget.indeterminate = n > 0 && n < this.rowTargets.length
  }
}
