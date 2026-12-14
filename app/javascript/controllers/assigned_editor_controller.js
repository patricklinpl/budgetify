import { Controller } from "@hotwired/stimulus"

// Display/edit presentation only. The field controller still validates and the
// submit controller still owns saving, errors and uncertain-outcome retries.
export default class extends Controller {
  static targets = [ "amount", "editor", "input", "error", "fallback" ]

  connect() {
    this.fallbackTarget.hidden = true
    if (this.errorTarget.hidden) this.close()
  }

  open() {
    this.amountTarget.hidden = true
    this.editorTarget.hidden = false
    this.inputTarget.focus()
    this.inputTarget.select()
  }

  leave() {
    // The field's blur action runs first. A changed value is now either being
    // saved or has an error that the user needs to see and correct.
    if (!this.pending && this.errorTarget.hidden) this.close()
  }

  saving() { this.pending = true }

  finished(event) {
    // A successful Turbo navigation will replace this row. Until then do not
    // reveal the old amount. On a failed request keep the editor and its text.
    if (!event.detail?.success) this.pending = false
  }

  cancel() {
    if (!this.pending) this.close(true)
  }

  close(restoreFocus = false) {
    this.amountTarget.hidden = false
    this.editorTarget.hidden = true
    if (restoreFocus) this.amountTarget.focus()
  }
}
