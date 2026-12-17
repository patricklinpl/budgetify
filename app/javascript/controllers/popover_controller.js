import { Controller } from "@hotwired/stimulus"

// Anchored popover with a pointer (#71 overlay captures). A distinct
// primitive from the modal dialog (DLG-01) and the menu (DLG-04): it holds
// rich content (a question, a help link, small forms) and stays anchored to
// its trigger, overlaying the page without changing the layout behind it and
// without making the page inert.
// Dismissal is side-effect free: Escape or an outside click closes the
// popover, emits popover:dismiss and returns focus to the trigger (or to the
// trigger's menu when the trigger itself is gone, so focus never lands on
// <body>). Viewport fit: the panel opens below its trigger, flips above when
// there is more room above, lines up with the trigger's right edge when it
// would run past the right edge, and scrolls inside a capped height when
// neither side has room. The pointer tracks the trigger's center.
const GAP = 8
export default class extends Controller {
  static targets = [ "trigger", "panel" ]

  // A native details host keeps its summary and form usable without JS.
  get disclosure() { return this.element instanceof HTMLDetailsElement }
  get isOpen() { return this.disclosure ? this.element.open : !this.panelTarget.hidden }

  setOpen(open) {
    if (this.disclosure) this.element.open = open
    else this.panelTarget.hidden = !open
    this.triggerTarget.setAttribute("aria-expanded", String(open))
  }

  // Marks the controller as live so tests can tell a click before JS
  // connected from a click that was ignored afterwards.
  connect() {
    this.element.dataset.popoverReady = "true"
    if (this.disclosure) {
      this.triggerTarget.setAttribute("aria-expanded", String(this.isOpen))
      if (this.isOpen) this.place()
    }
    this.outside = (e) => { if (!e.composedPath().includes(this.element)) this.close(false) }
    document.addEventListener("click", this.outside)
    // The panel's content can change size while it is open (the reconcile
    // prompt swaps its question for the balance field). Refit on those
    // changes; the panel's own placement writes are not observed, so this
    // cannot loop.
    this.refitObserver = new MutationObserver(() => {
      if (!this.isOpen) return
      this.place()
      // Focusing freshly shown content can scroll the window to reveal it
      // before the refit lands; once the page has no horizontal overflow,
      // that leftover scroll position is only an artifact, so clear it.
      if (window.scrollX > 0 && document.documentElement.scrollWidth <= document.documentElement.clientWidth) window.scrollTo(0, window.scrollY)
    })
    this.refitObserver.observe(this.panelTarget, { attributes: true, attributeFilter: [ "hidden" ], childList: true, subtree: true })
  }

  disconnect() {
    document.removeEventListener("click", this.outside)
    this.refitObserver?.disconnect()
  }

  toggle(event) {
    event.preventDefault()
    this.isOpen ? this.close(true) : this.open(event)
  }

  open(event) {
    if (event) this.returnFocusTo = event.currentTarget
    this.setOpen(true)
    this.dispatch("open")
    this.place()
    this.initialFocus()?.focus()
  }

  // Where focus lands when a popover opens, mirroring the dialog contract:
  // an [autofocus] element when the popover names one, else the first visible
  // field, else the first focusable element (a link or an action).
  initialFocus() {
    const panel = this.panelTarget
    const visible = (el) => el.isConnected && !el.disabled && !el.hidden && el.getClientRects().length > 0
    const autofocus = [ ...panel.querySelectorAll("[autofocus]") ].find(visible)
    if (autofocus) return autofocus
    const field = [ ...panel.querySelectorAll("input:not([type=hidden]), select, textarea") ].find(visible)
    if (field) return field
    const action = [ ...panel.querySelectorAll("a[href], button") ].find(visible)
    // A panel with only text (the Ready to Assign breakdown) takes focus
    // itself when it opts in with tabindex, so a screen reader enters it.
    return action || (panel.hasAttribute("tabindex") ? panel : undefined)
  }

  place() {
    const panel = this.panelTarget
    panel.classList.remove("popover__panel--above", "popover__panel--end")
    panel.style.maxHeight = ""
    panel.style.left = ""
    const trigger = this.triggerTarget.getBoundingClientRect()
    const height = panel.scrollHeight
    const below = window.innerHeight - trigger.bottom - GAP
    const above = trigger.top - GAP
    const flip = height > below && above > below
    if (flip) panel.classList.add("popover__panel--above")
    // The pointer gap (margin) sits outside the panel's height, so the cap
    // must leave room for it too, or the panel runs past the window edge.
    const style = getComputedStyle(panel)
    const margin = (parseFloat(style.marginTop) || 0) + (parseFloat(style.marginBottom) || 0)
    const room = (flip ? above : below) - margin
    if (height > room) panel.style.maxHeight = `${Math.max(room, 0)}px`
    // Horizontal fit: default under the trigger's left edge; line up with its
    // right edge at the window edge; when that would run past the left edge
    // (narrow screens), pin the panel to the window's edge instead. Either
    // way the panel never adds horizontal scrolling to the page.
    const width = document.documentElement.clientWidth
    if (panel.getBoundingClientRect().right > width - GAP) panel.classList.add("popover__panel--end")
    if (panel.getBoundingClientRect().left < GAP) {
      panel.classList.remove("popover__panel--end")
      panel.style.left = `${GAP - this.element.getBoundingClientRect().left}px`
    }
    this.placeArrow()
  }

  // The pointer sits at the trigger's center, measured against the panel's
  // actual left edge after any flip or edge alignment, clamped so it stays
  // on the panel.
  placeArrow() {
    const panel = this.panelTarget
    const trigger = this.triggerTarget.getBoundingClientRect()
    const left = trigger.left + trigger.width / 2 - panel.getBoundingClientRect().left
    const clamped = Math.min(Math.max(left, 12), panel.offsetWidth - 12)
    panel.style.setProperty("--popover-arrow", `${clamped}px`)
  }

  keydown(event) {
    if (event.key === "Escape" && this.isOpen) {
      event.preventDefault()
      this.close(true)
    }
  }

  // Opt-in (data-action focusout->popover#focusLeft): close when focus moves
  // to something outside this popover, without taking focus back.
  focusLeft(event) {
    if (event.relatedTarget && !this.element.contains(event.relatedTarget)) this.close(false)
  }

  triggerKey(event) {
    if (event.key === "ArrowDown" && !this.isOpen) {
      event.preventDefault()
      this.open(event)
    }
  }

  // An in-popover action that only closes (Cancel, No, a preview choice):
  // no side effects here; features listen for popover:choose or handle their
  // own actions.
  dismiss(event) {
    this.element.dispatchEvent(new CustomEvent("popover:choose", { bubbles: true, detail: { choice: event.currentTarget.dataset.choice } }))
    this.close(true)
  }

  cancel() { this.close(true) }

  close(restore) {
    if (!this.isOpen) return
    this.setOpen(false)
    this.element.dispatchEvent(new CustomEvent("popover:dismiss", { bubbles: true, detail: { reason: restore ? "close" : "outside" } }))
    this.status(`${this.panelTarget.dataset.popoverName || "Popover"} closed`)
    if (restore) this.restoreFocus()
  }

  // Focus goes back to the opener. When the opener can no longer take focus
  // (it was a menu item and the menu has closed, or it was removed), it goes
  // to the trigger of the menu that held it, so focus never falls to <body>.
  restoreFocus() {
    const opener = this.returnFocusTo || this.triggerTarget
    const focusable = (el) => !!el && el.isConnected && !el.disabled && !el.hidden && el.getClientRects().length > 0
    const menuTrigger = opener.closest?.("[data-controller~=menu]")?.querySelector("[data-menu-target=trigger]")
    const target = [ opener, menuTrigger ].find(focusable)
    if (target) target.focus()
  }

  status(text) {
    const live = document.getElementById("dialog-status")
    if (live) live.textContent = text
  }
}

// end of popover controller
