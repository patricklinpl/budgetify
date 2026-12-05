import { Controller } from "@hotwired/stimulus"

// Searchable checkbox tree for report filters (#312). The markup is a plain
// <details> with a form submit button, so Done works before this controller
// connects; this adds the search box, group checkboxes, Select All/None and
// Cancel, which puts back what was ticked when the panel opened.
export default class extends Controller {
  static targets = [ "search", "group", "item", "box" ]

  connect() {
    this.element.dataset.filterPickerReady = "true"
    this.element.addEventListener("toggle", () => { if (this.element.open) this.snapshot() })
    if (this.element.open) this.snapshot()
    this.syncGroups()
  }

  snapshot() { this.saved = this.boxTargets.map((box) => box.checked) }

  search() {
    const query = this.searchTarget.value.trim().toLowerCase()
    this.itemTargets.forEach((item) => { item.hidden = query !== "" && !item.dataset.label.includes(query) })
    this.groupTargets.forEach((group) => {
      group.hidden = query !== "" && !group.querySelector("[data-filter-picker-target=item]:not([hidden])")
    })
  }

  toggleGroup(event) {
    const group = event.currentTarget.closest("[data-filter-picker-target=group]")
    group.querySelectorAll("[data-filter-picker-target=box]").forEach((box) => { if (!box.closest("label").hidden) box.checked = event.currentTarget.checked })
    this.syncGroups()
  }

  sync() { this.syncGroups() }

  selectAll() { this.setVisible(true) }
  selectNone() { this.setVisible(false) }

  cancel() {
    this.boxTargets.forEach((box, i) => { box.checked = this.saved ? this.saved[i] : box.defaultChecked })
    this.syncGroups()
    this.searchTarget.value = ""
    this.search()
    this.element.open = false
  }

  setVisible(checked) {
    this.boxTargets.forEach((box) => { if (!box.closest("label").hidden) box.checked = checked })
    this.syncGroups()
  }

  syncGroups() {
    this.groupTargets.forEach((group) => {
      const boxes = [ ...group.querySelectorAll("[data-filter-picker-target=box]") ]
      const head = group.querySelector("[data-filter-picker-group-box]")
      if (!head || boxes.length === 0) return
      const on = boxes.filter((box) => box.checked).length
      head.checked = on === boxes.length
      head.indeterminate = on > 0 && on < boxes.length
    })
  }
}
