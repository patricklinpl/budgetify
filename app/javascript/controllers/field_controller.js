import { Controller } from "@hotwired/stimulus"
import { evaluateCurrency, formatMilliunits, parseDate } from "controllers/lib/currency_expression"

// Editor field convention (FRM-02, FRM-03, FRM-05, FRM-07):
//   Enter commits, Escape cancels and restores the prior value, leaving the
//   field (blur) commits with the same validation. Invalid input shows an
//   inline error, keeps the typed text, and never writes.
// data-field-kind-value: "currency" | "date" | "text"
export default class extends Controller {
  static targets = [ "input", "error", "status" ]
  // defer: the server owns the result (grid rows). Commit keeps the typed text,
  // announces "Saving" and never claims "Saved" or reformats with a currency.
  static values = { kind: String, committed: String, defer: Boolean, serverBaseline: Boolean, allowBlank: Boolean, emptyMessage: String }

  connect() {
    if (!this.hasCommittedValue) this.committedValue = this.inputTarget.value
    this.element.dataset.fieldReady = "true"
  }

  keydown(event) {
    if (event.key === "Enter") { event.preventDefault(); this.commit() }
    if (event.key === "Escape") { event.preventDefault(); this.cancel() }
  }

  blur() {
    if (this.inputTarget.value !== (this.lastSubmitted ?? this.committedValue)) this.commit()
  }

  commit() {
    const text = this.inputTarget.value
    let result
    if (this.allowBlankValue && !this.inputTarget.required && text.trim() === "") {
      result = { ok: true, display: "", raw: "" }
    } else if (this.kindValue === "currency") {
      let r = evaluateCurrency(text)
      // A field can word its own refusal of an empty amount (#403).
      if (!r.ok && this.emptyMessageValue && text.replace(/[$\s]/g, "") === "") r = { ok: false, error: this.emptyMessageValue }
      result = r.ok ? { ok: true, display: formatMilliunits(r.milliunits), raw: r.milliunits } : r
    } else if (this.kindValue === "date") {
      const iso = parseDate(text)
      // FRM-07: an invalid typed date reverts to the committed date with a visible cue.
      if (!iso) {
        // The restored value is valid, so the field is valid again and Save stays enabled.
        this.inputTarget.value = this.committedValue
        return this.showRestoreNotice(`"${text.trim()}" is not a valid date. Restored ${this.committedValue}. Use MM/DD/YYYY.`)
      }
      result = { ok: true, display: text.trim(), raw: iso }
    } else {
      result = text.trim() === "" && this.inputTarget.required ? { ok: false, error: "This field is required" } : { ok: true, display: text, raw: text }
    }
    if (!result.ok) return this.showError(result.error)
    this.clearError()
    if (this.deferValue) {
      if (this.serverBaselineValue) this.lastSubmitted = text
      else this.committedValue = text
      this.element.dataset.committedRaw = result.raw
      this.say("Saving")
      this.element.dispatchEvent(new CustomEvent("field:commit", { bubbles: true, detail: { raw: result.raw } }))
      return
    }
    this.inputTarget.value = result.display
    this.committedValue = result.display
    this.element.dataset.committedRaw = result.raw
    this.say(`Saved ${result.display}`)
    this.element.dispatchEvent(new CustomEvent("field:commit", { bubbles: true, detail: { raw: result.raw } }))
  }

  cancel() {
    this.inputTarget.value = this.committedValue
    this.lastSubmitted = undefined
    this.clearError()
    this.say("Edit cancelled, previous value restored")
    this.element.dispatchEvent(new CustomEvent("field:cancel", { bubbles: true }))
  }

  showError(message) {
    this.element.classList.add("field--invalid")
    this.inputTarget.setAttribute("aria-invalid", "true")
    this.errorTarget.textContent = message
    this.errorTarget.hidden = false
    this.element.dispatchEvent(new CustomEvent("field:invalid", { bubbles: true }))
  }

  showRestoreNotice(message) {
    this.clearError()
    this.errorTarget.classList.add("field__error--notice")
    this.errorTarget.textContent = message
    this.errorTarget.hidden = false
    this.say(message)
    this.element.dispatchEvent(new CustomEvent("field:restored", { bubbles: true }))
  }

  clearError() {
    this.errorTarget.classList.remove("field__error--notice")
    this.element.classList.remove("field--invalid")
    this.inputTarget.removeAttribute("aria-invalid")
    this.errorTarget.textContent = ""
    this.errorTarget.hidden = true
  }

  // Typing again clears a stale error.
  typing() { if (this.element.classList.contains("field--invalid")) this.clearError() }

  // A client-side preview replaces the editable baseline only; don't say
  // "Saving" or imply any server write. The form still owns final validation.
  preview() {
    this.committedValue = this.inputTarget.value
    this.clearError()
    this.say("")
    this.element.dispatchEvent(new CustomEvent("field:restored", { bubbles: true }))
  }

  say(text) { if (this.hasStatusTarget) this.statusTarget.textContent = text }

  // Calendar picker: picking a day fills the typed field in the same format.
  pick(event) {
    const [ y, m, d ] = event.currentTarget.dataset.date.split("-")
    this.inputTarget.value = `${m}/${d}/${y}`
    this.commit()
  }
}
