import { Controller } from "@hotwired/stimulus"
import { Turbo } from "@hotwired/turbo-rails"

// Register display and date choices are independent URL options. If a
// second link is activated before Turbo replaces the register, the rendered
// URL predates the first choice. Carry both choices (including resets) to
// the replacement visit. Dates and the toolbar are in different regions,
// so listen at the document and match only this register's marked links.
// Leave native links alone for modifiers, new tabs and non-Turbo visits.
export default class extends Controller {
  static values = { path: String }

  connect() { this.pending = new Map() }

  follow(event) {
    const { originalEvent, url } = event.detail
    if (event.defaultPrevented || !originalEvent || !url) return

    const param = event.target.dataset.registerDisplayParam
    if (!param) return

    const destination = new URL(url)
    if (destination.origin !== window.location.origin || destination.pathname !== this.pathValue) return

    event.target.closest("#register-view")?.hidePopover()
    this.pending.set(param, destination.searchParams.get(param))
    const renderedDestination = destination.href
    for (const [ key, value ] of this.pending) {
      if (value === null) {
        if (destination.searchParams.has(key)) destination.searchParams.delete(key)
      } else if (destination.searchParams.get(key) !== value) {
        destination.searchParams.set(key, value)
      }
    }
    if (destination.href === renderedDestination) return

    // Turbo has already captured the original link URL. Cancel both the
    // intercepted visit and the browser's default link navigation.
    event.preventDefault()
    originalEvent.preventDefault()
    Turbo.visit(destination.href)
  }
}
