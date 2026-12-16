import { Controller } from "@hotwired/stimulus"

// New ordinary transactions only. Suggestions are form values, not writes.
export default class extends Controller {
  static targets = [ "payee", "category", "choice" ]

  connect() {
    this.suggestion = this.choiceTarget.value === "suggested" ?
      { payee: this.payeeKey, category: this.categoryTarget.value } : null
  }

  choose() {
    this.choiceTarget.value = "manual"
    this.suggestion = null
  }

  clearStale() {
    if (!this.suggestion || this.suggestion.payee === this.payeeKey) return
    if (!this.categoryTarget.disabled && this.categoryTarget.value === this.suggestion.category) {
      this.categoryTarget.value = ""
    }
    this.suggestion = null
    this.choiceTarget.value = ""
  }

  fill() {
    if (this.choiceTarget.value === "manual" || this.categoryTarget.disabled || this.categoryTarget.value !== "") return
    const payee = this.payeeKey
    // The exact spelling first, then the payee with the lowest id, as on the server.
    const matches = Array.from(this.payeeTarget.list.options).filter((option) => this.key(option.value) === payee)
    const option = matches.find((option) => option.value === this.payeeTarget.value.trim()) ||
      matches.find((option) => "payeeFirst" in option.dataset) || matches[0]
    const category = option?.dataset.categoryDefault
    if (!category) return

    this.categoryTarget.value = category
    this.suggestion = { payee, category }
    this.choiceTarget.value = "suggested"
  }

  get payeeKey() { return this.key(this.payeeTarget.value) }

  // Close to NameCheck.key on the server, which checks the suggestion again on save.
  key(text) {
    return text.trim().normalize("NFC").toUpperCase().toLowerCase().replace(/ς/g, "σ").normalize("NFC")
  }
}
