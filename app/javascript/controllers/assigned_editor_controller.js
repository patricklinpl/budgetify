import { Controller } from "@hotwired/stimulus"
import { Turbo } from "@hotwired/turbo-rails"

// The field owns validation and submit owns requests. This controller keeps an
// uncertain attempt distinct from the last amount rendered by the server.
export default class extends Controller {
  static targets = [ "amount", "editor", "input", "error", "fallback" ]

  connect() {
    this.fallbackTarget.hidden = true
    const restoreFocus = this.amountTarget.hasAttribute("data-assigned-editor-restore-focus")
    this.amountTarget.removeAttribute("data-assigned-editor-restore-focus")
    if (this.errorTarget.hidden) this.close(restoreFocus && document.activeElement === document.body)
  }

  disconnect() {
    this.reconciliationRender?.abort()
  }

  open() {
    this.amountTarget.hidden = true
    this.editorTarget.hidden = false
    this.inputTarget.focus()
    this.inputTarget.select()
  }

  leave() {
    if (!this.pending && !this.uncertain && this.errorTarget.hidden) this.close()
  }

  saving(event) {
    if (this.pending) event.stopImmediatePropagation()
    else this.pending = true
  }

  receive(event) {
    const reply = event.detail.fetchResponse
    // Only the app's explicit rejected response proves that the financial write
    // did not happen. Let Turbo render that page, including its inline error.
    if (!reply.succeeded && !this.rejected(reply)) event.preventDefault()
  }

  rejected(reply) {
    return reply?.statusCode === 422 && reply.header("X-Budgetify-Assignment-Rejected") === "true"
  }

  finished(event) {
    const { success, fetchResponse } = event.detail
    if (success) return // Turbo will replace this row with the new amount.
    this.pending = false
    if (this.rejected(fetchResponse)) return
    this.uncertain = true
    this.notice("Could not confirm the save. Press Enter to retry or Escape to check the saved amount.")
  }

  escape(event) {
    if (this.pending || this.uncertain) {
      event.preventDefault()
      event.stopImmediatePropagation()
      if (!this.pending) this.checkSavedAmount()
    }
  }

  async checkSavedAmount() {
    this.pending = true
    this.notice("Checking the saved amount…")
    const input = this.inputTarget
    const mayRestore = document.activeElement === input
    try {
      // A PATCH may have committed before its response was lost. Read the page
      // once without cache and render the server's full grid and totals together.
      const response = await fetch(location.href, { cache: "no-store", signal: AbortSignal.timeout(10000), headers: { Accept: "text/html" } })
      if (!response.ok || !response.headers.get("Content-Type")?.includes("text/html")) throw new Error()
      const responseHTML = await response.text()
      const page = new DOMParser().parseFromString(responseHTML, "text/html")
      const newAmount = page.getElementById(input.id)?.closest("form")?.querySelector("[data-assigned-editor-target='amount']")
      if (!newAmount) throw new Error()
      if (!this.element.isConnected) return
      newAmount.setAttribute("data-assigned-editor-restore-focus", "")
      const render = this.reconciliationRender = new AbortController()
      document.addEventListener("turbo:before-render", (event) => {
        const incoming = event.detail.newBody.querySelector("[data-assigned-editor-restore-focus]")
        if (!incoming) return
        render.abort()
        const renderBody = event.detail.render
        event.detail.render = (currentBody, newBody) => {
          // Check at replacement time, not when Escape or the read started.
          if (!mayRestore || document.activeElement !== input) incoming.removeAttribute("data-assigned-editor-restore-focus")
          return renderBody(currentBody, newBody)
        }
      }, { signal: render.signal })
      Turbo.cache.clear()
      Turbo.visit(response.url, { action: "replace", shouldCacheSnapshot: false, response: {
        statusCode: response.status, redirected: response.redirected, responseHTML: page.documentElement.outerHTML
      } })
    } catch {
      this.pending = false
      if (this.element.isConnected) this.notice("Could not check the saved amount. Your text is kept. Press Enter to retry the save or Escape to check again.")
    }
  }

  notice(message) {
    this.errorTarget.textContent = message
    this.errorTarget.hidden = false
  }

  cancel() { this.close(true) }

  close(restoreFocus = false) {
    this.amountTarget.hidden = false
    this.editorTarget.hidden = true
    if (restoreFocus) this.amountTarget.focus()
  }
}
