import { Controller } from "@hotwired/stimulus"

// Keeps a <details> open or closed across reloads and Turbo navigation, in
// localStorage under the key given as the value. Used by the sidebar CLOSED
// section (YNAB keeps its collapse across a reload [reference, captured
// 2026-12-02]; where YNAB stores it is unknown, so this is per browser
// [engineering]).
export default class extends Controller {
  static values = { key: String }

  connect() {
    const stored = window.localStorage.getItem(this.keyValue)
    if (stored !== null) this.element.open = stored === "true"
    this.onToggle = () => window.localStorage.setItem(this.keyValue, String(this.element.open))
    this.element.addEventListener("toggle", this.onToggle)
  }

  disconnect() {
    this.element.removeEventListener("toggle", this.onToggle)
  }
}
