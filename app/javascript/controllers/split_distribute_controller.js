import { Controller } from "@hotwired/stimulus"
import { evaluateCurrency, MAX_MILLIUNITS } from "controllers/lib/currency_expression"

const LIMIT = BigInt(MAX_MILLIUNITS / 10)
const abs = (n) => n < 0n ? -n : n
const sign = (n) => n < 0n ? -1n : 1n

// Multiply and round in integer cents, including for mixed signs.
function roundedShare(line, total, sum) {
  const numerator = line * total
  const denominator = abs(sum)
  const magnitude = abs(numerator)
  const quotient = magnitude / denominator
  const rounded = quotient + (2n * (magnitude % denominator) >= denominator ? 1n : 0n)
  return rounded * sign(numerator) * sign(sum)
}

export default class extends Controller {
  static targets = [ "button", "total", "row", "message" ]
  static values = { saveLabel: { type: String, default: "Save split" } }

  connect() { this.buttonTarget.hidden = false }

  distribute() {
    // #414 [inferred]: scale each amount proportionally and give the rounding
    // difference to the first filled row. The editor preview never submits.
    this.clearMessage()
    const total = this.readPair(this.totalTarget)
    if (total === null || total === false || total === 0n) return this.say("Enter one nonzero total outflow or inflow before distributing.")

    const rows = this.rowTargets.map((row) => ({ row, cents: this.readPair(row) }))
    if (rows.some(({ cents }) => cents === false)) return this.say("Enter one valid outflow or inflow per split row before distributing.")
    const filled = rows.filter(({ cents }) => cents !== null)
    const sum = filled.reduce((value, entry) => value + entry.cents, 0n)
    // An empty or net-zero split has no scale. Don't guess at a distribution
    // which reverses the direction of a line or exceeds the input limit.
    if (sum === 0n) return this.say("Split amounts must add up to a nonzero amount to distribute. Adjust them manually.")
    if (sign(sum) !== sign(total)) return this.say("The total and split amounts must both be an outflow or both be an inflow. Adjust them manually.")

    const shares = filled.map(({ cents }) => roundedShare(cents, total, sum))
    shares[0] += total - shares.reduce((value, share) => value + share, 0n)
    if (shares.some((share, i) => {
      const wasOutflow = this.pair(filled[i].row)[0].value.trim() !== ""
      return abs(share) >= LIMIT || (share !== 0n && (share < 0n) !== wasOutflow)
    })) {
      return this.say("These amounts cannot be distributed without reversing a split or exceeding the amount limit. Adjust them manually.")
    }
    shares.forEach((share, i) => this.writePair(filled[i], share))
    this.say(`Split amounts distributed. Nothing is saved until you press ${this.saveLabelValue}.`)
  }

  readPair(element) {
    const [ outflow, inflow ] = this.pair(element).map((input) => input.value.trim())
    if (outflow && inflow) return false
    if (!outflow && !inflow) return null
    const parsed = evaluateCurrency(outflow || inflow)
    if (!parsed.ok || parsed.milliunits < 0) return false
    return BigInt(parsed.milliunits / 10) * (outflow ? -1n : 1n)
  }

  pair(element) {
    return [ element.querySelector("[data-split-amount=outflow]"), element.querySelector("[data-split-amount=inflow]") ]
  }

  writePair({ row, cents }, share) {
    const [ outflow, inflow ] = this.pair(row)
    const out = share < 0n || (share === 0n && (cents < 0n || outflow.value.trim() !== ""))
    const magnitude = abs(share)
    const formatted = `${magnitude / 100n}.${String(magnitude % 100n).padStart(2, "0")}`
    outflow.value = out ? formatted : ""
    inflow.value = out ? "" : formatted
    this.pair(row).forEach((input) => input.dispatchEvent(new Event("split:preview", { bubbles: true })))
  }

  clearMessage() { this.messageTarget.textContent = "" }

  say(message) { this.messageTarget.textContent = message }
}
