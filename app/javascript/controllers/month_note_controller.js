import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  discard(event) {
    event.target.querySelector("form")?.reset()
  }
}
