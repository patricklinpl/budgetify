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
    const option = Array.from(this.payeeTarget.list.options).find((option) => option.value.toLowerCase() === payee)
    const category = option?.dataset.categoryDefault
    if (!category) return

    this.categoryTarget.value = category
    this.suggestion = { payee, category }
    this.choiceTarget.value = "suggested"
  }

  get payeeKey() { return this.payeeTarget.value.trim().toLowerCase() }
}
