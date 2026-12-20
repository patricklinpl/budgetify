import { Controller } from "@hotwired/stimulus"

// Start the draft with a POST so amounts, memo and payee never go in the URL.
// The original Add Transaction form never saves a preliminary journal row.
export default class extends Controller {
  static targets = [ "open" ]

  choose(event) {
    if (event.target.value === "split") this.element.requestSubmit(this.openTarget)
  }
}
