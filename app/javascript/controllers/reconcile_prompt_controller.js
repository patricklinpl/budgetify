import { Controller } from "@hotwired/stimulus"

// Reconcile prompt (#63): "Is your current balance X?" with No and Yes. No
// swaps the question for the balance field in the same dialog; Back and
// closing the dialog return to the question. Nothing is written here: Yes and
// Review difference are plain form posts.
export default class extends Controller {
  static targets = [ "ask", "entry", "input", "no" ]

  no() {
    this.askTarget.hidden = true
    this.entryTarget.hidden = false
    this.inputTarget.focus()
  }

  back() {
    this.reset()
    this.noTarget.focus()
  }

  reset() {
    this.askTarget.hidden = false
    this.entryTarget.hidden = true
  }
}
