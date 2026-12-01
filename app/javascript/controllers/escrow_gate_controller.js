import { Controller } from "@hotwired/stimulus"

// #66 LOAN-MORTGAGE-01 follow-up: the escrow/impound question belongs to a
// mortgage setup only. [reference, audit 2026-11-30] YNAB asks it for a
// mortgage, not for an auto loan. The fields hide while another type is
// chosen and are disabled so nothing submits for them; the server mirrors
// the gate, so a no-JS browser behaves the same.
export default class extends Controller {
  static targets = ["type", "escrow"]

  connect() {
    this.toggle()
  }

  toggle() {
    const mortgage = this.typeTarget.value === "mortgage"
    this.escrowTargets.forEach((el) => {
      el.hidden = !mortgage
      el.querySelectorAll("input, select").forEach((field) => { field.disabled = !mortgage })
    })
  }
}
