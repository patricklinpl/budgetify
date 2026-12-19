import { Controller } from "@hotwired/stimulus"

// Register row selection (#309). Shows a bottom bar with the selected count.
export default class extends Controller {
  static targets = [ "row", "all", "bar", "count", "exportLabel", "clearFlag", "flagItem", "total", "totalAmount", "approve", "reject", "match", "unmatch" ]
  static values = { currencyFormat: Object }

  connect() {
    this.privacyObserver = new MutationObserver(() => this.renderTotal())
    this.privacyObserver.observe(document.documentElement, { attributes: true, attributeFilter: [ "data-hide-amounts" ] })
    this.update()
  }

  disconnect() { this.privacyObserver?.disconnect() }

  toggleAll() {
    this.rowTargets.forEach((box) => { box.checked = this.allTarget.checked })
    this.update()
  }

  change() { this.update() }

  flagShortcut(event) {
    const menu = event.currentTarget
    if (menu.hidden || !menu.contains(document.activeElement) || event.defaultPrevented || event.repeat || event.isComposing ||
        event.altKey || event.ctrlKey || event.metaKey || event.shiftKey || !/^[0-6]$/.test(event.key)) return

    // Use the same form submitter as a click. A hidden Clear (no flagged
    // selection) is not available by keyboard either.
    const item = [...menu.querySelectorAll("button[aria-keyshortcuts]:not(:disabled)")]
      .find((button) => button.getAttribute("aria-keyshortcuts") === event.key && button.getClientRects().length > 0)
    if (!item) return
    event.preventDefault()
    item.click()
  }

  update() {
    const selected = this.rowTargets.filter((box) => box.checked)
    const n = selected.length
    const label = `${n} ${n === 1 ? "Transaction" : "Transactions"}`
    const outflows = selected.map((box) => box.dataset.selectionOutflow)
    // Use every row or no rows. Never show an outflow-only subtotal as the
    // total for a selection that contains an unverified row type.
    const totalSupported = n > 0 && outflows.every((amount) => /^-\d+$/.test(amount))
    this.selectedTotal = totalSupported ? outflows.reduce((sum, amount) => sum + BigInt(amount), 0n) : null
    this.countTarget.textContent = totalSupported ? `Selected Total (${n})` : label
    this.renderTotal()
    this.exportLabelTarget.textContent = label
    this.barTarget.hidden = n === 0
    // The Flag menu offers Clear only when a selected row already has a flag.
    // The current flag shows a check mark when every selected row has the same flag.
    const colors = new Set(selected.map((box) => box.dataset.flagColor || ""))
    this.flagItemTargets.forEach((item) => item.setAttribute("aria-checked", String(colors.size === 1 && colors.has(item.dataset.flagColor))))
    if (this.hasClearFlagTarget) this.clearFlagTarget.hidden = !selected.some((box) => box.dataset.flagged === "true")
    // #415 Approve and Reject need a row that needs approval, Match exactly two rows,
    // Unmatch only matched rows. The server refuses with a reason in any case.
    const needsApproval = selected.some((box) => box.dataset.approved === "false")
    if (this.hasApproveTarget) this.approveTarget.hidden = !needsApproval
    if (this.hasRejectTarget) this.rejectTarget.hidden = !needsApproval
    if (this.hasMatchTarget) this.matchTarget.hidden = n !== 2
    if (this.hasUnmatchTarget) this.unmatchTarget.hidden = !(n > 0 && selected.every((box) => box.dataset.matched === "true"))
    this.allTarget.checked = n > 0 && n === this.rowTargets.length
    this.allTarget.indeterminate = n > 0 && n < this.rowTargets.length
  }

  renderTotal() {
    const hasTotal = this.selectedTotal !== null && this.selectedTotal !== undefined
    const hidden = document.documentElement.getAttribute("data-hide-amounts") === "on"
    // CSS hides the amount immediately on privacy changes; never insert a
    // formatted amount while hidden, even when the user changes selection.
    this.totalAmountTarget.textContent = hasTotal && !hidden ? this.formatOutflow(this.selectedTotal) : ""
    this.totalTarget.hidden = !hasTotal
  }

  formatOutflow(milliunits) {
    // Mirror CurrencyFormat's display rounding after summing exact milliunits.
    const fmt = this.currencyFormatValue
    const digits = Math.min(3, Math.max(0, fmt.decimal_digits))
    const scale = 10n ** BigInt(3 - digits)
    const rounded = (-milliunits + scale / 2n) / scale
    const divisor = 10n ** BigInt(digits)
    const whole = String(rounded / divisor)
    const sep = fmt.group_separator
    const grouped = fmt.group_style === "indian" && whole.length > 3
      ? whole.slice(0, -3).replace(/\B(?=(\d{2})+(?!\d))/g, () => sep) + sep + whole.slice(-3)
      : whole.replace(/\B(?=(\d{3})+(?!\d))/g, () => sep)
    const number = digits === 0 ? grouped : grouped + fmt.decimal_separator + String(rounded % divisor).padStart(digits, "0")
    const symbol = fmt.display_symbol ? fmt.currency_symbol : ""
    return "-" + (fmt.symbol_first ? symbol + number : number + symbol)
  }
}
