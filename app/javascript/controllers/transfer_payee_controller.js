import { Controller } from "@hotwired/stimulus"

// Register, schedule and split editors: a "To/From <account>" payee is a transfer or card payment.
// As in the reference, picking one replaces the category: the Category control
// shows the card's Credit Card Payments category or "Category not needed" and
// is disabled, so nothing the user chose is saved or dropped without showing.
// Clearing the payee brings back the category that was selected before.
//
// The typed text is read as the server reads it (app/models/payee_text.rb):
// the prefix in any letter case, with or without a space after it, and the
// name trimmed of every kind of space. A "To/From" also names a loan that is
// offered as "Payment:". The row's own ordinary payee text stays ordinary.

// What the server strips from submitted text: unlike trim(), no other spaces.
const strip = (text) => text.replace(/^[\0\t\n\v\f\r ]+|[\0\t\n\v\f\r ]+$/g, "")

function read(text) {
  const stripped = strip(text)
  const prefix = [ "to/from", "payment:" ].find((candidate) => stripped.toLowerCase().startsWith(candidate))
  return prefix && { prefix, name: stripped.slice(prefix.length).trim().toLowerCase() }
}

export default class extends Controller {
  static targets = [ "payee", "category", "replacement", "status" ]
  static values = { labels: Object, kept: String }

  connect() { this.sync() }

  transferLabel(text) {
    if (this.hasKeptValue && strip(text) === this.keptValue) return
    const typed = read(text)
    if (!typed?.name) return
    const named = Object.keys(this.labelsValue).filter((label) => read(label)?.name === typed.name)
    // A card and a loan can share a name: the label with the typed prefix wins.
    return named.find((label) => read(label).prefix === typed.prefix) ??
      (typed.prefix === "to/from" ? named[0] : undefined)
  }

  sync() {
    const key = this.transferLabel(this.payeeTarget.value)
    const select = this.categoryTarget
    if (key !== undefined) {
      if (!select.disabled) this.previous = select.value
      this.replacementTarget.textContent = this.labelsValue[key]
      this.replacementTarget.hidden = false
      this.replacementTarget.selected = true
      select.disabled = true
      this.statusTarget.textContent = `Category: ${this.labelsValue[key]}`
    } else if (select.disabled) {
      select.disabled = false
      this.replacementTarget.hidden = true
      select.value = this.previous || ""
      this.statusTarget.textContent = ""
    }
  }
}
