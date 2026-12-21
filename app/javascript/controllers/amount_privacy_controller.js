import { Controller } from "@hotwired/stimulus"

// #59 VIEW-05: Hide Amounts. After the warning's Continue, every amount in the
// shell (sidebar balances, plan grid and summary, inspector, registers,
// reports, dialogs) reads as a mask, and money fields are locked read-only so
// no amount edit can be saved. Unhide Amounts puts back the exact text each
// node had. The choice is remembered per browser in localStorage
// [engineering] and applied to <html> before first paint by
// layouts/_display_preferences_head. Display only: no stored value changes.
//
// What counts as an amount: text in the plan's currency format (symbol,
// separators and decimal digits come from the plan, as values on this
// controller), the "$" placeholder format some shell helpers still use, and
// any number inside an element marked as money (.money, .data-table__money,
// .shell-pill-amount, .status-pill). Text, title and aria-label are masked;
// the original text is kept in memory only and restored on Unhide. Where an
// amount sits among names or dates that no pattern can tell apart (chart
// titles and labels, <option>), the page supplies the masked variant in
// data-private-text / data-private-aria-label. The "exact N.NNN" sub-cent form
// is masked wherever it appears.
export const KEY = "budgetify.hideAmounts"
export const MASK = "•••••"
const SCOPE = ".money, .data-table__money, .shell-pill-amount, .status-pill, .budget-grid__exact"
const SKIP = "script, style, textarea, noscript, [contenteditable], [data-amount-privacy-ignore]"
const MONEY_INPUTS = "input.field__input--money, .data-table__money input:not([type=hidden]):not([type=checkbox]):not([type=radio]):not([type=submit])"
const MONEY_ACTIONS = "button[data-amount-privacy-action]"
const ATTRS = [ "title", "aria-label" ]

const escape = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")

export default class extends Controller {
  static targets = [ "toggle" ]
  static values = { symbol: String, decimal: String, group: String, digits: Number }

  connect() {
    this.buildPatterns()
    this.texts = new Map()
    this.attrs = new Map()
    this.observer = new MutationObserver((records) => this.observe(records))
    this.beforeCache = () => this.coverAndRestore()
    this.onStorage = (event) => { if (event.key === KEY || event.key === null) this.syncFromStorage() }
    document.addEventListener("turbo:before-cache", this.beforeCache)
    window.addEventListener("storage", this.onStorage)
    this.syncFromStorage()
    this.syncToggles()
  }

  disconnect() {
    document.removeEventListener("turbo:before-cache", this.beforeCache)
    window.removeEventListener("storage", this.onStorage)
    this.stop()
  }

  toggleTargetConnected() { this.syncToggles() }

  get hidden() { return document.documentElement.getAttribute("data-hide-amounts") === "on" }

  // localStorage is the shared choice across this browser's tabs. The head
  // script applies it before first paint on a full load; Turbo keeps <html>
  // across visits, so an already-open tab re-reads it here on every connect and
  // whenever another tab writes it (the window "storage" event). The plan menu's
  // Hide/Unhide label follows the same state.
  syncFromStorage() {
    let stored
    try { stored = window.localStorage.getItem(KEY) === "on" } catch (e) { stored = this.hidden }
    if (stored === this.hidden) {
      if (stored) this.start()
      return
    }
    if (stored) {
      document.documentElement.setAttribute("data-hide-amounts", "on")
      this.start()
    } else {
      document.documentElement.removeAttribute("data-hide-amounts")
      this.stop()
    }
    this.syncToggles()
    this.announce(stored ? "Amounts hidden." : "Amounts shown.")
  }

  // Plan menu item: Hide Amounts opens the warning (the item carries
  // data-dialog-id="hide-amounts-dialog"); Unhide Amounts acts at once.
  toggle(event) {
    if (this.hidden) return this.unhide()
    const dialog = this.application.getControllerForElementAndIdentifier(this.element, "dialog")
    dialog?.open({ currentTarget: event.currentTarget })
  }

  // dialog:confirm from the warning's Continue.
  hide() {
    try { window.localStorage.setItem(KEY, "on") } catch (e) { /* this page only */ }
    document.documentElement.setAttribute("data-hide-amounts", "on")
    this.start()
    this.syncToggles()
    this.announce("Amounts hidden.")
  }

  unhide() {
    try { window.localStorage.removeItem(KEY) } catch (e) { /* this page only */ }
    document.documentElement.removeAttribute("data-hide-amounts")
    this.stop()
    this.syncToggles()
    this.announce("Amounts shown.")
  }

  syncToggles() {
    const label = this.hidden ? "Unhide Amounts" : "Hide Amounts"
    this.toggleTargets.forEach((item) => { if (item.textContent.trim() !== label) item.textContent = label })
  }

  announce(text) {
    const status = document.getElementById("display-status")
    if (status) status.textContent = text
  }

  buildPatterns() {
    const symbol = escape(this.symbolValue || "$")
    const decimal = escape(this.decimalValue || ".")
    const digits = this.hasDigitsValue ? this.digitsValue : 2
    const group = this.groupValue ? `[${escape(this.groupValue)}\\u00a0\\u202f]` : null
    const whole = group ? `\\d{1,3}(?:${group}\\d{2,3})+|\\d+` : "\\d+"
    const number = digits > 0 ? `(?:${whole})${decimal}\\d{${digits}}` : `(?:${whole})`
    const sign = "[-\\u2212+]?"
    const plan = digits > 0
      ? `${sign}(?:${symbol}\\s?)?${number}(?:\\s?${symbol})?`
      : `${sign}${symbol}\\s?${number}|${sign}${number}\\s?${symbol}`
    const placeholder = `${sign}\\$\\s?\\d[\\d,]*(?:\\.\\d+)?`
    // Not part of a longer number, and never a percentage (shares stay readable).
    const exactValue = `(?<=\\bexact\\s)[-\\u2212]?\\d+(?:\\.\\d+)?`
    const amount = `${exactValue}|(?<![\\w.,])(?:${placeholder}|${plan})(?![\\d%]|[.,]\\d|\\s%)`
    this.amountPattern = new RegExp(amount, "gu")
    // Inside an element marked as money, any other number is masked too: a
    // symbol-less amount, a plain integer in a zero-decimal currency, or the
    // exact sub-cent value. Counts and percentages are not amounts, and no
    // element marked as money holds a date (dates stay readable).
    const decimalNumber = `${sign}\\d[\\d.,'\\u00a0\\u202f]*[.,]\\d+`
    const integer = `${sign}\\d+`
    this.scopePattern = new RegExp(
      `${amount}|(?<![\\d.,])(?:exact\\s+)?${decimalNumber}(?![\\d%]|\\s%)|(?<![\\d.,])(?:exact\\s+)?${integer}(?![\\d.,%]|\\s%)`, "gu")
  }

  start() {
    this.maskTree(this.element)
    this.observer.observe(this.element, { subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: ATTRS })
    document.documentElement.setAttribute("data-amounts-masked", "")
  }

  // Turbo caches this page a tick after before-cache and shows the next one
  // later still, so the cache needs the real text back while this page is
  // still in the document. Cover the shell first (display_options.css) so that
  // text is never painted; the next page's controller lifts the cover.
  coverAndRestore() {
    document.documentElement.removeAttribute("data-amounts-masked")
    this.stop()
  }

  // Restore every node and attribute this controller masked, and unlock the fields.
  stop() {
    this.observer?.disconnect()
    for (const [ node, { original, masked } ] of this.texts) {
      if (node.data === masked) node.data = original
    }
    for (const [ element, saved ] of this.attrs) {
      for (const [ name, { original, masked } ] of Object.entries(saved)) {
        if (element.getAttribute(name) === masked) element.setAttribute(name, original)
      }
    }
    this.texts?.clear()
    this.attrs?.clear()
    this.element.querySelectorAll("[data-amount-privacy-locked]").forEach((input) => {
      input.readOnly = false
      delete input.dataset.amountPrivacyLocked
    })
    this.element.querySelectorAll("[data-amount-privacy-action-locked]").forEach((button) => {
      button.disabled = false
      delete button.dataset.amountPrivacyActionLocked
    })
  }

  observe(records) {
    for (const record of records) {
      if (record.type === "characterData") this.maskText(record.target)
      else if (record.type === "attributes") this.maskAttribute(record.target, record.attributeName)
      else record.addedNodes.forEach((node) => {
        if (node.nodeType === Node.TEXT_NODE) this.maskText(node)
        else if (node.nodeType === Node.ELEMENT_NODE) this.maskTree(node)
      })
    }
  }

  maskTree(root) {
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT)
    for (let node = walker.nextNode(); node; node = walker.nextNode()) this.maskText(node)
    const elements = [ root, ...root.querySelectorAll(ATTRS.map((a) => `[${a}]`).join(", ")) ]
    elements.forEach((el) => ATTRS.forEach((name) => this.maskAttribute(el, name)))
    const inputs = root.matches?.(MONEY_INPUTS) ? [ root ] : [ ...root.querySelectorAll(MONEY_INPUTS) ]
    inputs.forEach((input) => this.lock(input))
    const actions = root.matches?.(MONEY_ACTIONS) ? [ root ] : [ ...root.querySelectorAll(MONEY_ACTIONS) ]
    actions.forEach((button) => this.lockAction(button))
  }

  maskText(node) {
    const parent = node.parentElement
    if (!parent || parent.closest(SKIP)) return
    const seen = this.texts.get(node)
    if (seen && seen.masked === node.data) return
    // A column header is a label ("DEC 2026"), not an amount.
    const pattern = parent.closest(SCOPE) && !parent.closest("th") ? this.scopePattern : this.amountPattern
    const masked = parent.getAttribute("data-private-text") ?? node.data.replace(pattern, MASK)
    if (masked === node.data) return this.texts.delete(node)
    this.texts.set(node, { original: node.data, masked })
    node.data = masked
  }

  maskAttribute(element, name) {
    if (!element.hasAttribute?.(name) || element.closest(SKIP)) return
    const value = element.getAttribute(name)
    const saved = this.attrs.get(element) || {}
    if (saved[name]?.masked === value) return
    const override = name === "aria-label" ? element.getAttribute("data-private-aria-label") : null
    const masked = override ?? value.replace(this.amountPattern, MASK)
    if (masked === value) return
    saved[name] = { original: value, masked }
    this.attrs.set(element, saved)
    element.setAttribute(name, masked)
  }

  // Locked, not disabled: the field still submits its unchanged value, so
  // saving the rest of a form never changes an amount.
  lock(input) {
    if (input.readOnly || input.closest(SKIP)) return
    input.readOnly = true
    input.dataset.amountPrivacyLocked = ""
  }

  // These actions change the amount values even though their inputs are
  // read-only. Only restore buttons that this controller disabled.
  lockAction(button) {
    if (button.disabled || button.closest(SKIP)) return
    button.disabled = true
    button.dataset.amountPrivacyActionLocked = ""
  }
}
