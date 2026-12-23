import { Controller } from "@hotwired/stimulus"

// Payees manager selection (#65 PAYEE-03). Counts the ticked payees, enables
// Combine from two, and fills the Combine dialog with the selected names. The
// Bulk cleanup uses the same checkboxes, but only accepts an unused selection.
// The Combine name starts on the first selected payee; the server decides which payee
// is kept, so this is only a starting value.
export default class extends Controller {
  static targets = [ "box", "count", "combine", "name", "list", "selectUnused", "deleteIds", "deleteButton" ]

  connect() {
    if (this.hasSelectUnusedTarget) this.selectUnusedTarget.disabled = false
    this.change()
  }

  get selected() { return this.boxTargets.filter((box) => box.checked) }

  change() {
    if (!this.hasCountTarget) return
    const selected = this.selected
    const n = selected.length
    this.countTarget.textContent = `${n} ${n === 1 ? "payee" : "payees"} selected`
    this.combineTarget.disabled = n < 2
    this.deleteButtonTarget.disabled = n === 0 || selected.some((box) => box.dataset.unused !== "true")
    this.deleteIdsTarget.replaceChildren(...selected.map((box) => {
      const input = document.createElement("input")
      input.type = "hidden"
      input.name = box.name
      input.value = box.value
      return input
    }))
  }

  selectUnused() {
    this.boxTargets.forEach((box) => { box.checked = box.dataset.unused === "true" })
    this.change()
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
