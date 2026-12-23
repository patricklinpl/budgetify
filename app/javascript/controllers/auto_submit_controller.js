import { Controller } from "@hotwired/stimulus"

// Submits the form when a select changes, so the choice is saved with no Save
// button (#417: changing a payee renaming rule from Contains to Is).
export default class extends Controller {
  submit() {
    this.element.requestSubmit()
  }
}
