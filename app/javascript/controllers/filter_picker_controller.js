import { Controller } from "@hotwired/stimulus"

// Searchable checkbox tree for report filters (#312). The markup is a plain
// <details> with a form submit button, so Done works before this controller
// connects; this adds the search box, group checkboxes, Select All/None and
// Reset on popover dismissal puts back what was ticked when it opened.
export default class extends Controller {
  static targets = [ "search", "group", "item", "box" ]

  connect() {
    this.element.dataset.filterPickerReady = "true"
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
    this.syncGroups()
  }

  toggleGroup(event) {
    const group = event.currentTarget.closest("[data-filter-picker-target=group]")
    this.visibleGroupBoxes(group).forEach((box) => { box.checked = event.currentTarget.checked })
    this.syncGroups()
  }

  sync() { this.syncGroups() }

  selectAll() { this.setVisible(true) }
  selectNone() { this.setVisible(false) }

  reset() {
    this.boxTargets.forEach((box, i) => { box.checked = this.saved ? this.saved[i] : box.defaultChecked })
    this.searchTarget.value = ""
    this.search()
  }

  setVisible(checked) {
    this.boxTargets.forEach((box) => { if (!box.closest("label").hidden) box.checked = checked })
    this.syncGroups()
  }

  // The group checkbox describes the same search results it can toggle.
  visibleGroupBoxes(group) {
    return [ ...group.querySelectorAll("[data-filter-picker-target=box]") ].filter((box) => !box.closest("label").hidden)
  }

  syncGroups() {
    this.groupTargets.forEach((group) => {
      const boxes = this.visibleGroupBoxes(group)
      const head = group.querySelector("[data-filter-picker-group-box]")
      if (!head) return
      const on = boxes.filter((box) => box.checked).length
      head.checked = boxes.length > 0 && on === boxes.length
      head.indeterminate = on > 0 && on < boxes.length
    })
  }
}
