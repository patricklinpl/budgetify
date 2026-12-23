import { Controller } from "@hotwired/stimulus"
import { evaluateCurrency } from "controllers/lib/currency_expression"

// FRM-05: submit stays disabled while any required field is empty or invalid.
// A disabled input is not submitted (and the browser skips its validation),
// so it never counts as missing. An error on a field that is disabled or
// hidden (inside a [hidden] container) does not count either: it would lock
// the form with no visible reason (#55: an invalid mortgage escrow hidden and
// disabled by the type gate). The error stays on the field and counts again
// once the field is shown and enabled.
export default class extends Controller {
  static targets = [ "submit" ]

  connect() { this.update() }

  update() {
    const required = [ ...this.element.querySelectorAll("[required]") ].filter((el) => !el.disabled)
    const missing = required.some((el) => el.value.trim() === "")
    const invalid = [ ...this.element.querySelectorAll(".field--invalid:not([data-static])") ]
      .some((field) => this.active(field.querySelector("input, select, textarea") || field))
    // Opt-in fields can gate on the amount draft before Enter/blur shows the
    // field's normal inline error. The server still validates on submit.
    const invalidCurrencyDraft = [ ...this.element.querySelectorAll("[data-form-currency-draft]") ]
      .some((field) => this.active(field) && !evaluateCurrency(field.value).ok)
    this.submitTargets.forEach((button) => { button.disabled = missing || invalid || invalidCurrencyDraft })
  }

  active(el) {
    return !el.disabled && !el.closest("[hidden]")
  }
}
