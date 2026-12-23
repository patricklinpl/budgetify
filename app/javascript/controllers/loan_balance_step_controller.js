import { Controller } from "@hotwired/stimulus"

// Mirrors the draft acceptance rules in BalanceUpdatesController. This only
// gates Next after Stimulus connects; the server still validates each POST.
const BALANCE = /^-?\d{1,12}(\.\d{1,2})?$/
const RATE = /^\d{1,3}(\.\d{1,4})?$/
// Match Ruby String#strip rather than trimming extra Unicode whitespace.
const trimDraft = (value) => value.replace(/^[\x00\t\n\v\f\r ]+|[\x00\t\n\v\f\r ]+$/g, "")

export default class extends Controller {
  static targets = [ "draft", "next" ]
  static values = { kind: String }

  connect() { this.update() }

  update() {
    const draft = trimDraft(this.draftTarget.value)
    const valid = this.kindValue === "balance"
      ? BALANCE.test(draft.replace(/[$,]/g, ""))
      : RATE.test(draft) && Number(draft) <= 100
    this.nextTarget.disabled = !valid
  }
}
