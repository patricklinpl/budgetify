import { Controller } from "@hotwired/stimulus"

// Payees manager selection (#65 PAYEE-03). Counts the ticked payees, enables
// Combine from two, and fills the Combine dialog with the selected names. The
// name field starts on the first selected payee; the server decides which payee
// is kept, so this is only a starting value.
export default class extends Controller {
  static targets = [ "box", "count", "combine", "name", "list" ]

  connect() { this.change() }

  get selected() { return this.boxTargets.filter((box) => box.checked) }

  change() {
    const n = this.selected.length
    this.countTarget.textContent = `${n} ${n === 1 ? "payee" : "payees"} selected`
    this.combineTarget.disabled = n < 2
  }

  // Runs before dialog#open on the Combine button.
  prepare() {
    const names = this.selected.map((box) => box.dataset.name)
    this.listTarget.replaceChildren(...names.map((name) => {
      const item = document.createElement("li")
      item.textContent = name
      return item
    }))
    if (this.nameTarget.value.trim() === "") this.nameTarget.value = names[0] || ""
  }
}
