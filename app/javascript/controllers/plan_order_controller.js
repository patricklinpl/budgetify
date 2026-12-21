import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static values = { focus: String, keyboard: Boolean }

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
    return this.element.contains(form) ? form.querySelector("button:not(:disabled)") : null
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
    this.mark(target && target.closest("tr"))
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
    source.elements.before.value = target.elements.source.value
    source.requestSubmit()
    source.elements.before.value = ""
  }

  leave(event) {
    if (!this.element.contains(event.relatedTarget)) this.mark(null)
  }

  clear() {
    this.mark(null)
    this.source = null
  }

  targetFor(event) {
    const target = event.target.closest("tr")?.querySelector("[data-plan-order-form]")
    if (!target || !this.source || target === this.source) return null
    return target.dataset.planOrderScope === this.source.dataset.planOrderScope ? target : null
  }

  mark(row) {
    this.marked?.classList.remove("plan-order__drop-before")
    this.marked = row
    row?.classList.add("plan-order__drop-before")
  }
}
