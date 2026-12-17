import { Controller } from "@hotwired/stimulus"

// The server can reopen the popover with a refused draft. Dismissing it
// restores the saved amount, not the value attribute that carries that draft.
export default class extends Controller {
  static targets = [ "field", "input", "error" ]
  static values = { saved: String }

  discard() {
    this.inputTarget.value = this.savedValue
    this.inputTarget.removeAttribute("aria-invalid")
    this.inputTarget.removeAttribute("autofocus")
    this.fieldTarget.classList.remove("field--invalid")
    this.errorTarget.hidden = true
    this.errorTarget.textContent = ""
  }
}
