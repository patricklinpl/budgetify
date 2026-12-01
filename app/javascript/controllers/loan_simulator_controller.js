import { Controller } from "@hotwired/stimulus"

// Loan payoff simulator (#66 LOAN-02): recomputes the projection in-page
// when the Monthly Payment or one-time extra changes (Enter or leaving the
// field), shows Reset All once anything differs from the defaults, and
// never persists anything.
// [reference, 2026-11-30] the math is YNAB's closed-form fractional-count
// formula, identical to LoanPayoff on the server and verified against the
// live simulator and audit oracle points:
//   c = ln(n / (n - t*e)) / ln(1 + e),  interest = round(c*n - t)
// [engineering] the one-time extra is unobserved in the reference; it is
// modeled as an immediate principal reduction in the current month, so the
// projection runs on (principal - extra) and the extra is added to the
// total remaining to pay.
export default class extends Controller {
  static targets = [
    "payment", "extra", "payableBlock", "payoffDate", "paymentsRemaining",
    "neverNote", "originalPayoff", "comparisonBlock", "comparisonHeading",
    "interestFigure", "interestLabel", "timeFigure", "timeLabel",
    "totalsBlock", "remainingTotal", "interestFigureTotal", "reset"
  ]
  static values = {
    principal: Number, rate: Number, minimum: Number, escrow: Number,
    defaultPayment: Number, firstMonth: String
  }

  enter(event) {
    if (event.key === "Enter") { event.preventDefault(); this.recalculate() }
  }

  recalculate() {
    const payment = this.parseMoney(this.paymentTarget.value)
    const extra = this.extraTarget.value.trim() === "" ? 0 : this.parseMoney(this.extraTarget.value)
    if (payment === null || extra === null || payment < 0 || extra < 0) return

    const extraApplied = Math.min(extra, this.principalValue)
    const t = this.principalValue - extraApplied
    const e = this.rateValue / 100 / 12
    // [reference, 2026-11-30] YNAB's toAmortizationParams amortizes
    // paymentAmount - escrowAmount; the payment input stays the full lender
    // amount.
    const result = this.project(t, e, payment - this.escrowValue)

    if (result.status === "paid_off") {
      const count = Math.ceil(result.c)
      const first = new Date(this.firstMonthValue + "T00:00:00")
      const payoff = new Date(first.getFullYear(), first.getMonth() + count - 1, 1)
      this.payoffDateTarget.textContent = this.monthYear(payoff)
      this.paymentsRemainingTarget.textContent = count
      this.payableBlockTarget.hidden = false
      this.neverNoteTarget.hidden = true

      const neutral = this.project(this.principalValue, e, this.minimumValue - this.escrowValue)
      const neutralCount = Math.ceil(neutral.c)
      if (payment === this.minimumValue && extraApplied === 0) {
        this.comparisonHeadingTarget.textContent = "Paying the minimum every month"
        this.interestFigureTarget.textContent = this.money(neutral.interest)
        this.interestLabelTarget.textContent = "Interest Remaining"
        this.timeFigureTarget.textContent = this.timeSpan(neutralCount)
        this.timeLabelTarget.textContent = "Time Remaining"
      } else if (payment >= this.minimumValue) {
        this.comparisonHeadingTarget.textContent =
          `Paying +${this.money(payment - this.minimumValue)} extra every month`
        this.interestFigureTarget.textContent = this.money(this.cent(neutral.interest) - this.cent(result.interest))
        this.interestLabelTarget.textContent = "Interest Savings"
        this.timeFigureTarget.textContent = this.timeSpan(neutralCount - count)
        this.timeLabelTarget.textContent = "Time Savings"
      } else {
        // [engineering] below-minimum payments are unobserved in the
        // reference; the comparison stays against the minimum and can go
        // negative.
        this.comparisonHeadingTarget.textContent =
          `Paying ${this.money(this.minimumValue - payment)} less than the minimum every month`
        this.interestFigureTarget.textContent = this.money(this.cent(neutral.interest) - this.cent(result.interest))
        this.interestLabelTarget.textContent = "Interest Savings"
        this.timeFigureTarget.textContent = this.timeSpan(neutralCount - count)
        this.timeLabelTarget.textContent = "Time Savings"
      }
      // [engineering] the comparison needs a paying neutral (minimum) plan;
      // against a never-paying one the savings figures are meaningless.
      this.comparisonBlockTarget.hidden = neutral.status !== "paid_off"

      // [reference, 2026-11-30] the remaining total amortizes the NET
      // payment (payment minus escrow), matching the server's
      // plan.total_payment; the gross amount was double-counting escrow.
      this.remainingTotalTarget.textContent = this.money(extraApplied + Math.round((payment - this.escrowValue) * result.c))
      this.interestFigureTotalTarget.textContent = this.money(result.interest)
      this.totalsBlockTarget.hidden = false
    } else {
      this.payableBlockTarget.hidden = true
      this.neverNoteTarget.hidden = false
      this.comparisonBlockTarget.hidden = true
      this.totalsBlockTarget.hidden = true
    }

    const changed = payment !== this.defaultPaymentValue || extraApplied !== 0
    this.originalPayoffTarget.hidden = !changed
    this.resetTarget.hidden = !changed
  }

  reset() {
    this.paymentTarget.value = this.money(this.defaultPaymentValue)
    this.extraTarget.value = ""
    this.recalculate()
  }

  // The reference solver (module "my" in YNAB's bundle): exact fractional
  // count, no iteration. t principal, e monthly rate, n payment, i final
  // balance (0).
  project(t, e, n) {
    const i = 0
    if (i === t) return { status: "paid_off", c: 0, interest: 0 }
    const r = Math.round(t * e)
    if (n >= t + r) return { status: "paid_off", c: 1, interest: r }
    // [engineering] net payment of zero or less (escrow eating the whole
    // payment) never pays off, even at a zero rate - guard before the
    // zero-rate division. Mirrors LoanPayoff.project on the server.
    if (n <= 0) return { status: "infinite", c: 0, interest: 0 }
    if (e === 0) return { status: "paid_off", c: (t - i) / n, interest: 0 }
    const o = n - i * e, a = n - t * e
    if (a === 0) return { status: "constant", c: 0, interest: 0 }
    if (a < 0) return { status: "infinite", c: 0, interest: 0 }
    const c = Math.log(o / a) / Math.log(1 + e)
    return { status: "paid_off", c: c, interest: Math.round(c * n - (t - i)) }
  }

  parseMoney(text) {
    const cleaned = text.replace(/[^0-9.\-]/g, "")
    if (cleaned === "" || isNaN(Number(cleaned))) return null
    return Math.round(Number(cleaned) * 1000)
  }

  // [reference, captured 2026-12-01] each plan's interest rounds to the
  // cent before the savings difference ($921.04 - $797.43 = $123.61, not
  // the round-after-subtract $123.62).
  cent(milliunits) {
    return Math.round(milliunits / 10) * 10
  }

  money(milliunits) {
    const negative = milliunits < 0
    const formatted = new Intl.NumberFormat("en-US", { style: "currency", currency: "USD" })
      .format(Math.abs(milliunits) / 1000)
    return negative ? `-${formatted}` : formatted
  }

  monthYear(date) {
    return date.toLocaleString("en-US", { month: "short", year: "numeric" })
  }

  // [engineering] whole-year spans of a year or more show as years
  // ("3 years" observed at 36 months), everything else as months.
  timeSpan(months) {
    const sign = months < 0 ? "-" : ""
    const abs = Math.abs(months)
    if (abs >= 12 && abs % 12 === 0) {
      const years = abs / 12
      return `${sign}${years} ${years === 1 ? "year" : "years"}`
    }
    return `${sign}${abs} ${abs === 1 ? "month" : "months"}`
  }
}
