import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static values = { focus: String, keyboard: Boolean, moveLink: Boolean }

  connect() {
    if (this.keyboardValue) {
      this.restoreKeyboardFocus()
    } else {
      this.focusControl()?.focus()
    }
  }

  disconnect() {
    cancelAnimationFrame(this.focusFrame)
  }

  classifyClick(event) {
    const button = event.target.closest("button[name='direction']")
    const form = button?.closest("[data-plan-order-form]")
    if (form) form.elements.keyboard.value = event.detail === 0 ? "1" : ""
  }

  restoreKeyboardFocus() {
    if (!this.keyboardValue || !this.focusValue) return

    // Turbo scrolls the new page after rendering. Restore the focused row on
    // the next frame instead of letting that scroll leave focus off-screen.
    cancelAnimationFrame(this.focusFrame)
    this.focusFrame = requestAnimationFrame(() => {
      const control = this.focusControl()
      if (!control) return

      control.focus({ preventScroll: true })
      const { top, bottom, left, right } = control.getBoundingClientRect()
      if (top < 0 || bottom > innerHeight || left < 0 || right > innerWidth) {
        control.scrollIntoView({ block: "center", inline: "nearest", behavior: "instant" })
      }
    })
  }

  focusControl() {
    if (!this.focusValue) return null

    const form = document.getElementById(`plan-order-${this.focusValue}`)
    if (!this.element.contains(form)) return null
    const link = form.closest("tr")?.querySelector("[data-plan-move-link]")
    return (this.moveLinkValue && link) || form.querySelector("button:not(:disabled)") || link
  }

  start(event) {
    const handle = event.target.closest(".plan-order__handle")
    if (!handle || !event.dataTransfer) return

    this.source = handle.closest("[data-plan-order-form]")
    event.dataTransfer.setData("text/plain", this.source.elements.source.value)
    event.dataTransfer.effectAllowed = "move"
  }

  over(event) {
    const target = this.targetFor(event)
    this.mark(target)
    if (!target) return

    event.preventDefault()
    event.dataTransfer.dropEffect = "move"
  }

  drop(event) {
    const target = this.targetFor(event)
    const source = this.source
    this.clear()
    if (!target || !source) return

    event.preventDefault()
    source.elements.keyboard.value = ""
    if (target.moveGroup) {
      target.moveForm.elements.destination.value = target.moveGroup
      target.moveForm.elements.placement.value = target.placement || ""
      target.moveForm.requestSubmit()
      target.moveForm.elements.placement.value = ""
      target.moveForm.elements.destination.value = ""
    } else {
      source.elements.before.value = target.form.elements.source.value
      source.requestSubmit()
      source.elements.before.value = ""
    }
  }

  leave(event) {
    if (!this.element.contains(event.relatedTarget)) this.mark(null)
  }

  clear() {
    this.mark(null)
    this.source = null
  }

  targetFor(event) {
    const row = event.target.closest("tr")
    const form = row?.querySelector("[data-plan-order-form]")
    if (!row || !this.source || form === this.source) return null
    if (form?.dataset.planOrderScope === this.source.dataset.planOrderScope) return { row, form }

    const moveGroup = row.dataset.planMoveGroup
    const moveForm = this.source.parentElement.querySelector("[data-plan-group-move-form]")
    // CAT-07 lands at the group top, even over an interior category.
    if (moveForm && !moveGroup && form?.elements.kind.value === "category" && row.dataset.group) {
      const { top, height } = row.getBoundingClientRect()
      if (event.clientY < top + height / 2) {
        const header = this.element.querySelector(`tr[data-group-id="${CSS.escape(row.dataset.group)}"][data-plan-move-group]`)
        if (header) return { row: header, moveGroup: row.dataset.group, moveForm, placement: "top" }
      }
    }
    if (moveForm && moveGroup && moveGroup !== this.source.dataset.planOrderScope) return { row, moveGroup, moveForm }
    return null
  }

  mark(target) {
    this.marked?.classList.remove("plan-order__drop-before", "plan-order__drop-group")
    this.marked = target?.row
    if (target) target.row.classList.add(target.moveGroup ? "plan-order__drop-group" : "plan-order__drop-before")
  }
}
