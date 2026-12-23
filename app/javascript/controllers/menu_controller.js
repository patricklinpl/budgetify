import { Controller } from "@hotwired/stimulus"

// Dropdown / context menu (DLG-04). Anchored to its trigger, arrow-key
// navigation, Escape and outside click close it, supports toggle items.
// Viewport fit: the list opens below its trigger; it flips above when it would
// run past the bottom of the viewport and there is more room above, lines up
// with the trigger's right edge when it would run past the right edge, and
// scrolls inside a capped height when neither side has room for all of it.
const GAP = 8
export default class extends Controller {
  static targets = [ "trigger", "list" ]
  static values = { preferAbove: Boolean }

  connect() {
    this.outside = (e) => { if (!e.composedPath().includes(this.element)) this.close(false) }
    document.addEventListener("click", this.outside)
  }

  disconnect() { document.removeEventListener("click", this.outside) }

  get items() {
    return [ ...this.listTarget.querySelectorAll("[role^=menuitem]:not(:disabled)") ]
      .filter((item) => item.getClientRects().length > 0)
  }

  toggle() { this.listTarget.hidden ? this.open() : this.close(true) }

  open() {
    this.listTarget.hidden = false
    this.place()
    this.triggerTarget.setAttribute("aria-expanded", "true")
    this.items[0]?.focus()
  }

  place() {
    const list = this.listTarget
    list.classList.remove("menu__list--above", "menu__list--end")
    list.style.maxHeight = ""
    const trigger = this.triggerTarget.getBoundingClientRect()
    const height = list.scrollHeight
    const below = window.innerHeight - trigger.bottom - GAP
    const above = trigger.top - GAP
    const flip = this.preferAboveValue
      ? height <= above || above > below
      : height > below && above > below
    if (flip) list.classList.add("menu__list--above")
    const room = flip ? above : below
    if (height > room) list.style.maxHeight = `${Math.max(room, 0)}px`
    if (list.getBoundingClientRect().right > document.documentElement.clientWidth - GAP) list.classList.add("menu__list--end")
  }

  close(restore) {
    if (this.listTarget.hidden) return
    this.listTarget.hidden = true
    this.triggerTarget.setAttribute("aria-expanded", "false")
    if (restore) this.triggerTarget.focus()
  }

  keydown(event) {
    const items = this.items
    const i = items.indexOf(document.activeElement)
    if (event.key === "ArrowDown") { event.preventDefault(); items[(i + 1) % items.length]?.focus() }
    else if (event.key === "ArrowUp") { event.preventDefault(); items[(i - 1 + items.length) % items.length]?.focus() }
    else if (event.key === "Home") { event.preventDefault(); items[0]?.focus() }
    else if (event.key === "End") { event.preventDefault(); items[items.length - 1]?.focus() }
    else if (event.key === "Escape") { event.preventDefault(); this.close(true) }
    // Resume normal Tab or Shift+Tab from the trigger, not from an item
    // about to become hidden. Do not cancel the browser's focus movement.
    else if (event.key === "Tab") this.close(true)
  }

  triggerKey(event) {
    if (event.key === "ArrowDown") { event.preventDefault(); this.open() }
  }

  choose(event) {
    const item = event.currentTarget
    if (item.getAttribute("role") === "menuitemcheckbox") {
      item.setAttribute("aria-checked", String(item.getAttribute("aria-checked") !== "true"))
    } else {
      this.close(true)
    }
    this.element.dispatchEvent(new CustomEvent("menu:choose", { bubbles: true, detail: { item: item.dataset.item } }))
  }
}

// end of menu controller
