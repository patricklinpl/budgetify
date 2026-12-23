import { Controller } from "@hotwired/stimulus"
import { evaluateCurrency } from "controllers/lib/currency_expression"

// Start the draft with a POST so amounts, memo and payee never go in the URL.
// The original Add Transaction form never saves a preliminary journal row.
export default class extends Controller {
  static targets = [ "open", "remaining" ]

  remainingTargetConnected() { this.updateRemaining() }

  choose(event) {
    if (event.target.value === "split") this.element.requestSubmit(this.openTarget)
  }

  // A manual adjustment is a draft. Read the inputs without changing them,
  // and use the shell's normal privacy masking for the displayed amount.
  updateRemaining(event) {
    if (!this.hasRemainingTarget || (event && !event.target.closest(".field:has([data-split-amount])"))) return

    const total = this.readPair(this.element.querySelector("[data-split-distribute-target=total]"))
    const rows = Array.from(this.element.querySelectorAll("[data-split-distribute-target=row]"), (row) => this.readPair(row))
    const summary = this.remainingTarget
    summary.hidden = total === null || rows.includes(null)
    if (summary.hidden) return

    const remaining = (total - rows.reduce((sum, row) => sum + row, 0)) * (total < 0 ? -1 : 1)
    summary.querySelector(".money").textContent = `${remaining < 0 ? "-" : ""}$${(Math.abs(remaining) / 1000).toFixed(2)}`
  }

  readPair(element) {
    const outflow = element.querySelector("[data-split-amount=outflow]").value.trim()
    const inflow = element.querySelector("[data-split-amount=inflow]").value.trim()
    if (outflow && inflow) return null
    if (!outflow && !inflow) return 0

    const amount = evaluateCurrency(outflow || inflow)
    return amount.ok && amount.milliunits >= 0 ? amount.milliunits * (outflow ? -1 : 1) : null
  }
}
