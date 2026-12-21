import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  static values = { focus: String }

  connect() {
    if (!this.focusValue) return

    const form = document.getElementById(`plan-order-${this.focusValue}`)
    if (this.element.contains(form)) form.querySelector("button:not(:disabled)")?.focus()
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
