import { Controller } from "@hotwired/stimulus"

// Presentation behavior for the table primitives (#69). No data logic:
// group collapse (TAB-02), progress bars on/off (TAB-04), optional columns
// (TAB-05), row selection state (TAB-01) and the inline editor host (TAB-06).
const BARS_KEY = "budgetify.tableBars"

export default class extends Controller {
  static targets = [ "table", "bulk", "collapseAll", "expandAll" ]

  connect() {
    const stored = window.localStorage.getItem(BARS_KEY)
    if (stored) document.documentElement.setAttribute("data-table-bars", stored)
    const on = document.documentElement.getAttribute("data-table-bars") !== "off"
    this.element.querySelectorAll("[data-action~='data-table#toggleBars']").forEach((box) => { box.checked = on })
    this.syncEditorSpan()
    this.restoreGroups()
  }

  // The editor row spans every visible column, including after columns hide.
  syncEditorSpan() {
    if (!this.hasTableTarget) return
    const visible = [ ...this.tableTarget.querySelectorAll("thead th") ].filter((th) => getComputedStyle(th).display !== "none").length
    this.tableTarget.querySelectorAll(".data-table__editor td").forEach((td) => { td.colSpan = visible })
  }

  // TAB-02: collapse hides member rows only; the group row and its totals stay.
  toggleGroup(event) {
    const button = event.currentTarget
    this.setGroup(button.closest("tr").dataset.groupId, button.getAttribute("aria-expanded") !== "true")
    this.saveGroups()
    this.syncBulk()
  }

  // GRID-COLLAPSE-01: Collapse all / Expand all drive the same per-group state.
  collapseAll(event) { this.setAll(false, event) }
  expandAll(event) { this.setAll(true, event) }

  setAll(expanded, event) {
    this.groupRows().forEach((tr) => this.setGroup(tr.dataset.groupId, expanded))
    this.saveGroups()
    this.syncBulk()
    // The clicked button hides itself; keep keyboard focus on a visible control.
    const clicked = event?.currentTarget
    if (clicked?.hidden) {
      const other = expanded ? this.collapseAllTarget : this.expandAllTarget
      if (!other.hidden) other.focus()
    }
  }

  groupRows() { return [ ...this.element.querySelectorAll("tr[data-group-id]") ] }

  setGroup(id, expanded) {
    const tr = this.groupRows().find((row) => row.dataset.groupId === id)
    if (!tr) return
    tr.querySelector("[data-action~='data-table#toggleGroup']")?.setAttribute("aria-expanded", String(expanded))
    this.element.querySelectorAll(`[data-group="${id}"]`).forEach((row) => { row.hidden = !expanded })
  }

  // Per plan and per browser, like the sidebar CLOSED section [engineering]; the
  // stored value is only the collapsed group ids, so other plans are untouched.
  get storageKey() { return this.hasBulkTarget ? this.bulkTarget.dataset.storageKey : null }

  storedCollapsed() {
    try { return new Set(JSON.parse(window.localStorage.getItem(this.storageKey)) || []) } catch { return new Set() }
  }

  saveGroups() {
    if (!this.storageKey) return
    const collapsed = this.storedCollapsed()
    this.groupRows().forEach((tr) => {
      const open = tr.querySelector("[data-action~='data-table#toggleGroup']")?.getAttribute("aria-expanded") === "true"
      if (open) collapsed.delete(tr.dataset.groupId); else collapsed.add(tr.dataset.groupId)
    })
    window.localStorage.setItem(this.storageKey, JSON.stringify([ ...collapsed ]))
  }

  restoreGroups() {
    if (this.storageKey) this.storedCollapsed().forEach((id) => this.setGroup(id, false))
    this.syncBulk()
  }

  syncBulk() {
    if (!this.hasBulkTarget) return
    const states = this.groupRows().map((tr) => tr.querySelector("[data-action~='data-table#toggleGroup']")?.getAttribute("aria-expanded") === "true")
    this.collapseAllTarget.hidden = !states.some(Boolean)
    this.expandAllTarget.hidden = states.every(Boolean)
    this.bulkTarget.hidden = states.length === 0
  }

  // TAB-04: document-level toggle, amounts untouched.
  toggleBars(event) {
    const value = event.currentTarget.checked ? "on" : "off"
    document.documentElement.setAttribute("data-table-bars", value)
    window.localStorage.setItem(BARS_KEY, value)
  }

  // TAB-05: hide or show optional columns without touching the data.
  toggleColumn(event) {
    const { column } = event.currentTarget.dataset
    const hidden = new Set((this.tableTarget.dataset.hide || "").split(" ").filter(Boolean))
    if (event.currentTarget.checked) hidden.delete(column); else hidden.add(column)
    this.tableTarget.dataset.hide = [ ...hidden ].join(" ")
    this.syncEditorSpan()
  }

  // TAB-01: selected state mirrors the checkbox.
  select(event) {
    event.currentTarget.closest("tr").classList.toggle("data-table__row--selected", event.currentTarget.checked)
  }

  // TAB-06: expand a row into its editor host and move focus into it.
  edit(event) {
    const row = event.currentTarget.closest("tr")
    const editor = document.getElementById(row.dataset.editorId)
    if (!editor) return
    row.classList.add("data-table__row--editing")
    editor.hidden = false
    event.currentTarget.setAttribute("aria-expanded", "true")
    this.syncEditorSpan()
    const focusable = editor.querySelector("input, select, textarea, button")
    if (focusable) focusable.focus()
    editor.dataset.returnTo = event.currentTarget.id
  }

  cancel(event) {
    const editor = event.currentTarget.closest("tr")
    editor.hidden = true
    editor.previousElementSibling.classList.remove("data-table__row--editing")
    const trigger = document.getElementById(editor.dataset.returnTo)
    if (trigger) { trigger.setAttribute("aria-expanded", "false"); trigger.focus() }
  }

  keydown(event) {
    if (event.key === "Escape") {
      const cancel = event.currentTarget.querySelector("[data-action~='data-table#cancel']")
      if (cancel) cancel.click()
    }
  }
}
