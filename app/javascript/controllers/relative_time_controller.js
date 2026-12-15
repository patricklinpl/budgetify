import { Controller } from "@hotwired/stimulus"

// Keeps a "Reconciled ... ago" headline current while the page stays open
// (#63 REC-06). Same scale as ReconciliationHelper#reconciled_ago_words; the
// server renders the first text, this only refreshes it.
export function agoWords(seconds) {
  const s = Math.max(0, seconds)
  const minutes = Math.round(s / 60)
  const hours = Math.round(s / 3600)
  const days = Math.round(s / 86400)
  const months = Math.round(s / 86400 / 30.4375)
  const years = Math.round(s / 86400 / 365.25)
  if (s < 45) return "a few seconds"
  if (s < 90) return "a minute"
  if (minutes < 45) return `${minutes} minutes`
  if (minutes < 90) return "an hour"
  if (hours < 22) return `${hours} hours`
  if (hours < 36) return "a day"
  if (days < 26) return `${days} days`
  if (days < 45) return "a month"
  if (days < 320) return `${Math.max(months, 2)} months`
  if (days < 548) return "a year"
  return `${Math.max(years, 2)} years`
}

export default class extends Controller {
  static values = { prefix: String }

  connect() {
    this.timer = setInterval(() => this.refresh(), 30000)
  }

  disconnect() {
    clearInterval(this.timer)
  }

  refresh() {
    const at = Date.parse(this.element.getAttribute("datetime"))
    if (Number.isNaN(at)) return
    this.element.textContent = `${this.prefixValue}${agoWords((Date.now() - at) / 1000)} ago`
  }
}
