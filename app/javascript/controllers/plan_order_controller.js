import { Controller } from "@hotwired/stimulus"

// Reorders groups and categories on the plan page and moves a category to
// another group (#411). Presentation only: a drop submits one PATCH and the
// server stores (or refuses) the result; the page then shows the stored order.
//
// Each group and category row has one "Move" button. Pointer: drag the button,
// a line marks where the row will land, a group takes its rows with it.
// Keyboard [engineering]: Enter or Space picks the row up, Up and Down move it
// (a category passes into the next group at the edge), Enter or Space drops
// it, Escape puts it back. A live region says the place. Escape, or a drag
// that ends outside the table, changes nothing.
export default class extends Controller {
  static targets = [ "status", "line" ]
  static values = { focus: String }

  connect() {
    this.held = null
    this.onKey = (event) => { if (event.key === "Escape" && this.drag) this.cancelDrag() }
    document.addEventListener("keydown", this.onKey)
    if (this.focusValue) {
      const button = this.element.querySelector(`[data-move-key="${CSS.escape(this.focusValue)}"]`)
      if (button) {
        button.focus({ preventScroll: true })
        // Turbo scrolls to the top after the render; bring the moved row into
        // view afterwards, without moving a page that already shows it [engineering].
        requestAnimationFrame(() => requestAnimationFrame(() => button.scrollIntoView({ block: "nearest", inline: "nearest" })))
      }
    }
  }

  disconnect() {
    document.removeEventListener("keydown", this.onKey)
    this.stopAutoScroll()
  }

  // ---- model read from the table -------------------------------------

  get tbody() { return this.element.querySelector("table tbody") }

  // [{ tr, id, name, rows: [{ tr, id, name }] }] in the order shown.
  groups() {
    const result = []
    this.tbody.querySelectorAll(":scope > tr").forEach((tr) => {
      if (tr.classList.contains("data-table__group")) {
        const button = tr.querySelector("[data-move-kind='group']")
        result.push({ tr, id: tr.dataset.groupId, name: button ? button.dataset.moveName : "", rows: [] })
      } else if (tr.classList.contains("data-table__row") && result.length) {
        const button = tr.querySelector("[data-move-kind='category']")
        if (button) result[result.length - 1].rows.push({ tr, id: button.dataset.moveId, name: button.dataset.moveName })
      }
    })
    return result
  }

  describe(button) {
    return { kind: button.dataset.moveKind, id: button.dataset.moveId, name: button.dataset.moveName, url: button.dataset.moveUrl }
  }

  // ---- keyboard --------------------------------------------------------

  key(event) {
    const button = event.currentTarget
    const key = event.key
    if (!this.held) {
      if (key === "Enter" || key === " ") { event.preventDefault(); this.pickUp(button) }
      return
    }
    if (this.held.button !== button) return
    if (key === "Enter" || key === " ") { event.preventDefault(); this.drop() }
    else if (key === "Escape") { event.preventDefault(); this.putBack() }
    else if (key === "ArrowUp" || key === "ArrowDown") { event.preventDefault(); this.step(key === "ArrowUp" ? -1 : 1) }
    else if (key === "Tab") this.putBack()
  }

  // The held button lost focus any other way than our own moves (a click on
  // the page, a window switch): put the row back so nothing unsaved stays on
  // screen and the keys keep working [engineering].
  blur(event) {
    if (!this.held || this.moving || this.held.button !== event.currentTarget) return
    const name = this.held.info.name
    this.putBack({ focus: false })
    this.announce(`${name} put back, because focus left the Move button.`)
  }

  // Runs a DOM move that may blur the held button, then focuses it again.
  keepFocus(button, work) {
    this.moving = true
    try { work() } finally {
      button.focus()
      this.moving = false
    }
  }

  // Space activates a button on keyup; the pick-up already ran on keydown.
  keyup(event) { if (event.key === " ") event.preventDefault() }

  // A click comes from a keyboard activation already handled by key().
  click(event) { event.preventDefault() }

  pickUp(button) {
    const info = this.describe(button)
    const groups = this.groups()
    this.held = { button, info, snapshot: this.snapshot(), start: this.place(info) }
    button.setAttribute("aria-pressed", "true")
    this.announce(`${info.name} picked up, ${this.sentence(info, groups)}. Use Up and Down to move, Enter to drop, Escape to cancel.`)
  }

  snapshot() {
    const open = Array.from(this.tbody.querySelectorAll("[aria-expanded]")).map((chevron) => ({ chevron, value: chevron.getAttribute("aria-expanded") }))
    return Object.assign(Array.from(this.tbody.querySelectorAll(":scope > tr")).map((tr) => ({ tr, hidden: tr.hidden, group: tr.dataset.group })), { open })
  }

  // Where the held row stands: its group id and index among that group's rows
  // (a group: its index among the groups).
  place(info) {
    const groups = this.groups()
    if (info.kind === "group") return { group: null, index: groups.findIndex((g) => g.id === info.id) }
    for (const group of groups) {
      const index = group.rows.findIndex((row) => row.id === info.id)
      if (index >= 0) return { group: group.id, index }
    }
    return { group: null, index: -1 }
  }

  sentence(info, groups) {
    if (info.kind === "group") {
      const index = groups.findIndex((g) => g.id === info.id)
      return `${index + 1} of ${groups.length}`
    }
    for (const group of groups) {
      const index = group.rows.findIndex((row) => row.id === info.id)
      if (index >= 0) return `${index + 1} of ${group.rows.length} in ${group.name}`
    }
    return ""
  }

  // The slots a category can take: every group, every place from the top to the end.
  categorySlots(info) {
    const slots = []
    this.groups().forEach((group) => {
      const others = group.rows.filter((row) => row.id !== info.id)
      for (let index = 0; index <= others.length; index++) slots.push({ group, index, others })
    })
    return slots
  }

  step(direction) {
    const { info, button } = this.held
    if (info.kind === "group") return this.stepGroup(info, button, direction)
    const slots = this.categorySlots(info)
    const current = slots.findIndex((slot) => slot.group.rows.some((row) => row.id === info.id) && this.rowIndex(slot.group, info.id) === slot.index)
    const next = slots[current + direction]
    if (!next) return
    const row = this.groups().flatMap((g) => g.rows).find((r) => r.id === info.id)
    this.keepFocus(button, () => this.placeCategory(row.tr, next.group, next.others[next.index] || null))
    this.announce(`${info.name}, ${this.sentence(info, this.groups())}`)
  }

  rowIndex(group, id) { return group.rows.findIndex((row) => row.id === id) }

  // Puts a category row at the end of `group` or in front of `beforeRow`.
  placeCategory(tr, group, beforeRow) {
    const anchor = beforeRow ? beforeRow.tr : this.endOf(group)
    this.tbody.insertBefore(tr, anchor)
    tr.dataset.group = group.id
    // A held row stays visible: a collapsed group opens (and stays open after
    // the drop) [engineering].
    this.openGroup(group)
    tr.hidden = false
  }

  openGroup(group) {
    const chevron = group.tr.querySelector("[aria-expanded]")
    if (!chevron || chevron.getAttribute("aria-expanded") !== "false") return
    chevron.setAttribute("aria-expanded", "true")
    group.rows.forEach((row) => { row.tr.hidden = false })
  }

  // The row after a group's last row (null at the end of the table).
  endOf(group) {
    const last = group.rows.length ? group.rows[group.rows.length - 1].tr : group.tr
    return last.nextElementSibling
  }

  stepGroup(info, button, direction) {
    const groups = this.groups()
    const index = groups.findIndex((g) => g.id === info.id)
    const next = groups[index + direction]
    if (!next) return
    const mine = groups[index]
    const block = [ mine.tr, ...mine.rows.map((r) => r.tr) ]
    const anchor = direction < 0 ? next.tr : this.endOf(next)
    this.keepFocus(button, () => block.forEach((tr) => this.tbody.insertBefore(tr, anchor)))
    this.announce(`${info.name}, ${this.sentence(info, this.groups())}`)
  }

  drop() {
    const { info } = this.held
    const request = this.requestFor(info)
    const changed = this.changedFromStart(info)
    this.finishHold()
    if (!changed) { this.announce(`${info.name} stays where it was.`); return }
    this.submit(info, request)
  }

  putBack({ focus = true } = {}) {
    const { snapshot, info } = this.held
    this.moving = true
    snapshot.forEach(({ tr, hidden, group }) => {
      this.tbody.appendChild(tr)
      tr.hidden = hidden
      if (group !== undefined) tr.dataset.group = group
    })
    snapshot.open.forEach(({ chevron, value }) => chevron.setAttribute("aria-expanded", value))
    this.finishHold()
    const button = this.element.querySelector(`[data-move-kind='${info.kind}'][data-move-id="${CSS.escape(info.id)}"]`)
    if (button && focus) button.focus()
    this.moving = false
    this.announce(`${info.name} put back.`)
  }

  finishHold() {
    this.held.button.removeAttribute("aria-pressed")
    this.held = null
  }

  // What the row now precedes: the next row of its group, or the group that
  // follows it. A blank `before` is the end.
  requestFor(info) {
    const groups = this.groups()
    if (info.kind === "group") {
      const index = groups.findIndex((g) => g.id === info.id)
      const next = groups[index + 1]
      return { before: next ? next.id : "" }
    }
    for (const group of groups) {
      const index = group.rows.findIndex((row) => row.id === info.id)
      if (index >= 0) {
        const next = group.rows[index + 1]
        return { group: group.id, before: next ? next.id : "" }
      }
    }
    return {}
  }

  changedFromStart(info) {
    const now = this.place(info)
    const start = this.held.start
    return now.group !== start.group || now.index !== start.index
  }

  // ---- pointer ---------------------------------------------------------

  down(event) {
    if (event.button !== 0 || this.held) return
    const button = event.currentTarget
    event.preventDefault()
    const info = this.describe(button)
    button.setPointerCapture?.(event.pointerId)
    this.drag = { button, info, pointerId: event.pointerId, slot: null, clientX: event.clientX, clientY: event.clientY }
    document.body.classList.add("plan-order--dragging")
    const row = button.closest("tr")
    row.classList.add("plan-order__lifted")
    this.drag.row = row
    this.updateLine(event)
    this.startAutoScroll()
  }

  move(event) {
    if (!this.drag || event.pointerId !== this.drag.pointerId) return
    this.drag.clientY = event.clientY
    this.drag.clientX = event.clientX
    this.updateLine(event)
  }

  // [engineering] While the pointer is within 48 px of the top or bottom edge
  // the page scrolls slowly (6 px a frame), for mouse and touch. It stops on
  // drop, Escape and at the ends of the page.
  startAutoScroll() {
    const edge = 48
    const step = () => {
      if (!this.drag) return
      const y = this.drag.clientY
      let delta = 0
      if (y < edge) delta = -6
      else if (y > window.innerHeight - edge) delta = 6
      if (delta !== 0) {
        const before = window.scrollY
        window.scrollBy(0, delta)
        if (window.scrollY !== before) this.updateLine({ clientX: this.drag.clientX, clientY: y })
      }
      this.scrollFrame = requestAnimationFrame(step)
    }
    this.scrollFrame = requestAnimationFrame(step)
  }

  stopAutoScroll() {
    if (this.scrollFrame) cancelAnimationFrame(this.scrollFrame)
    this.scrollFrame = null
  }

  up(event) {
    if (!this.drag || event.pointerId !== this.drag.pointerId) return
    const { info, slot } = this.drag
    const inside = this.inside(event)
    this.endDrag()
    if (!inside || !slot || slot.same) return
    this.submit(info, this.requestForSlot(info, slot))
  }

  cancelDrag() {
    if (this.drag) this.endDrag()
  }

  endDrag() {
    this.stopAutoScroll()
    this.drag.button.releasePointerCapture?.(this.drag.pointerId)
    this.drag.row.classList.remove("plan-order__lifted")
    document.body.classList.remove("plan-order--dragging")
    if (this.hasLineTarget) this.lineTarget.hidden = true
    this.drag = null
  }

  inside(event) {
    const rect = this.tbody.closest("table").getBoundingClientRect()
    return event.clientX >= rect.left && event.clientX <= rect.right && event.clientY >= rect.top && event.clientY <= rect.bottom
  }

  // The nearest place to the pointer: for a category, in front of any other
  // category row or at the end of any group; for a group, in front of any
  // group or at the end of the plan.
  updateLine(event) {
    const { info } = this.drag
    // A drop outside the table does nothing, so no line is shown there.
    if (event.clientX !== undefined && !this.inside(event)) {
      this.drag.slot = null
      this.drawLine(null)
      return
    }
    const groups = this.groups()
    const candidates = []
    if (info.kind === "group") {
      groups.forEach((group) => {
        if (group.id === info.id) return
        candidates.push({ y: group.tr.getBoundingClientRect().top, before: group })
      })
      candidates.push({ y: this.bottomOf(groups[groups.length - 1]), before: null })
    } else {
      groups.forEach((group) => {
        group.rows.forEach((row, index) => {
          if (row.id === info.id || row.tr.hidden) return
          candidates.push({ y: row.tr.getBoundingClientRect().top, group, before: row })
        })
        if (!group.tr.querySelector("[aria-expanded='false']")) candidates.push({ y: this.bottomOf(group), group, before: null })
      })
    }
    let best = null
    candidates.forEach((candidate) => {
      const distance = Math.abs(event.clientY - candidate.y)
      if (!best || distance < best.distance) best = { ...candidate, distance }
    })
    this.drag.slot = best
    if (best) best.same = this.isNoop(info, best)
    this.drawLine(best ? best.y : null)
  }

  // True when dropping there leaves the row where it is.
  isNoop(info, slot) {
    const groups = this.groups()
    if (info.kind === "group") {
      const index = groups.findIndex((g) => g.id === info.id)
      const next = groups[index + 1] || null
      return slot.before ? slot.before === next || slot.before.id === (next && next.id) : !next
    }
    const mine = groups.find((g) => g.rows.some((r) => r.id === info.id))
    const at = mine.rows.findIndex((r) => r.id === info.id)
    const next = mine.rows[at + 1] || null
    if (slot.group.id !== mine.id) return false
    return slot.before ? slot.before.id === (next && next.id) : !next
  }

  bottomOf(group) {
    const last = group.rows.length ? group.rows[group.rows.length - 1].tr : group.tr
    const visible = !last.hidden ? last : group.tr
    return visible.getBoundingClientRect().bottom
  }

  drawLine(y) {
    if (!this.hasLineTarget) return
    if (y === null) { this.lineTarget.hidden = true; return }
    const wrap = this.element.getBoundingClientRect()
    const table = this.tbody.closest("table").getBoundingClientRect()
    this.lineTarget.hidden = false
    this.lineTarget.style.top = `${y - wrap.top}px`
    this.lineTarget.style.left = `${table.left - wrap.left}px`
    this.lineTarget.style.width = `${table.width}px`
  }

  requestForSlot(info, slot) {
    if (info.kind === "group") return { before: slot.before ? slot.before.id : "" }
    return { group: slot.group.id, before: slot.before ? slot.before.id : "" }
  }

  // ---- saving ----------------------------------------------------------

  // Sends the PATCH as a real form, so Turbo follows the redirect and the page
  // shows the stored order, the notice or the refusal.
  submit(info, request) {
    const form = document.createElement("form")
    form.method = "post"
    form.action = info.url
    form.hidden = true
    const token = document.querySelector("meta[name='csrf-token']")
    const fields = { _method: "patch", authenticity_token: token ? token.content : "", ...request }
    Object.entries(fields).forEach(([name, value]) => {
      const input = document.createElement("input")
      input.type = "hidden"
      input.name = name
      input.value = value
      form.appendChild(input)
    })
    this.element.appendChild(form)
    form.requestSubmit()
  }

  announce(text) {
    if (this.hasStatusTarget) this.statusTarget.textContent = text
  }
}
