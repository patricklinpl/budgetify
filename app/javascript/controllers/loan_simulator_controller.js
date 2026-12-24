import { Controller } from "@hotwired/stimulus"

// Loan payoff simulator (#66 LOAN-02): recomputes the projection in-page
// when the Monthly Payment or one-time extra changes (Enter or leaving the
// field), shows "Reset all changes" [reference, captured 2026-12-01] once
// anything differs from the defaults, and never persists anything.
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
    "month", "monthError", "minimumWarning",
    "payment", "extra", "paymentError", "extraError", "payableBlock", "payoffDate", "paymentsRemaining",
    "noPayoff", "neverNote", "paymentHint", "originalPayoff", "comparisonBlock", "comparisonHeading",
    "interestFigure", "interestLabel", "timeFigure", "timeLabel",
    "totalsBlock", "remainingTotal", "principalFigure", "interestFigureTotal", "reset"
  ]
  static values = {
    principal: Number, rate: Number, minimum: Number, escrow: Number,
    defaultPayment: Number, firstMonth: String
  }

  connect() {
    // [reference, captured 2026-12-01] the paying-state hint: "$400.00 is
    // your current monthly target." The hint exists only with a paired
    // target, which is then the default payment.
    if (this.hasPaymentHintTarget) {
      this.targetHintText = `${this.money(this.defaultPaymentValue)} is your current monthly target.`
    }
  }

  enter(event) {
    if (event.key === "Enter") { event.preventDefault(); this.recalculate() }
  }

  // Chrome emits change for each segment and even each year digit. Defer
  // keyboard edits until commit so projecting a rounded payment cannot
  // overwrite the year in progress. A picker change is already complete.
  monthKey(event) {
    if (event.key === "Enter") {
      event.preventDefault()
      this.commitMonth()
    } else if (/^[a-z0-9]$/i.test(event.key) || ["Backspace", "Delete", "ArrowUp", "ArrowDown"].includes(event.key)) {
      this.typingMonth = true
    }
  }

  monthPointer() {
    this.typingMonth = false
  }

  monthChanged() {
    this.pendingMonth = true
    if (!this.typingMonth) this.commitMonth()
  }

  commitMonth() {
    this.typingMonth = false
    if (!this.pendingMonth) return
    this.pendingMonth = false
    const input = this.monthTarget
    if (!input.value || !input.validity.valid) {
      this.setInputError(input, this.monthErrorTarget, true)
      this.resetTarget.hidden = false
      return
    }

    const extra = this.extraAmount()
    if (extra === null || extra >= this.principalValue) {
      this.recalculate()
      return
    }

    // #66: same inclusive month count and cent ceiling as the debt editor.
    // [engineering] apply the one-time extra before solving, then add escrow
    // back to the net payment. Neither input changes the saved target.
    const [year, month] = input.value.split("-").map(Number)
    const [firstYear, firstMonth] = this.firstMonthValue.split("-").map(Number)
    const months = (year - firstYear) * 12 + month - firstMonth + 1
    const principal = this.principalValue - extra
    const rate = this.rateValue / 100 / 12
    const net = rate === 0 ? principal / months : rate * principal / (1 - Math.pow(1 + rate, -months))
    this.paymentTarget.value = ((Math.ceil(net / 10) * 10 + this.escrowValue) / 1000).toFixed(2)
    this.recalculate()
  }

  extraAmount() {
    return this.extraTarget.value.trim() === "" ? 0 : this.parseMoney(this.extraTarget.value)
  }

  recalculate() {
    const payment = this.parseMoney(this.paymentTarget.value)
    const extra = this.extraAmount()
    this.setInputError(this.paymentTarget, this.paymentErrorTarget, payment === null)
    this.setInputError(this.extraTarget, this.extraErrorTarget, extra === null)
    if (payment === null || extra === null) {
      this.resetTarget.hidden = false
      return
    }

    this.setInputError(this.monthTarget, this.monthErrorTarget, false)
    const extraApplied = Math.min(extra, this.principalValue)
    const t = this.principalValue - extraApplied
    // [engineering] An immediate payoff leaves no scheduled month to choose.
    // Cap surplus at the debt and preserve the recurring payment for editing.
    const covered = t === 0
    this.minimumWarningTarget.hidden = covered || payment >= this.minimumValue
    const e = this.rateValue / 100 / 12
    // [reference, 2026-11-30] YNAB's toAmortizationParams amortizes
    // paymentAmount - escrowAmount; the payment input stays the full lender
    // amount.
    // [reference, captured 2026-12-01] the never state triggers at or
    // below the EXACT unrounded monthly interest on the (extra-reduced)
    // principal, equality included (48.75 never pays at 9750 @ 6% while
    // 48.76 projects Oct 2168). The 0.001-milliunit normalization absorbs
    // float representation; the half-epsilon never flips an integer
    // payment.
    const exactInterest = Math.round(t * e * 1000) / 1000
    const result = this.project(t, e, payment - this.escrowValue)

    if (covered || payment - this.escrowValue > exactInterest + 0.005) {
      const count = Math.ceil(result.c)
      const first = new Date(this.firstMonthValue + "T00:00:00")
      const payoff = covered ? new Date(this.element.dataset.extraMonth + "T00:00:00") : new Date(first.getFullYear(), first.getMonth() + count - 1, 1)
      this.monthTarget.value = covered ? "" : `${payoff.getFullYear()}-${String(payoff.getMonth() + 1).padStart(2, "0")}`
      this.payoffDateTarget.textContent = this.monthYear(payoff)
      this.paymentsRemainingTarget.textContent = count
      this.payableBlockTarget.hidden = false
      this.noPayoffTarget.hidden = true
      this.neverNoteTarget.hidden = true
      // [reference, captured 2026-12-01] a paying payment shows the
      // target hint again ("$400.00 is your current monthly target.").
      if (this.hasPaymentHintTarget) this.paymentHintTarget.textContent = this.targetHintText

      const neutral = this.project(this.principalValue, e, this.minimumValue - this.escrowValue)
      const neutralCount = Math.ceil(neutral.c)
      if (payment === this.minimumValue && extraApplied === 0) {
        this.comparisonHeadingTarget.textContent = "Paying the minimum every month"
        this.interestFigureTarget.textContent = this.money(neutral.interest)
        this.interestLabelTarget.textContent = "Interest Remaining"
        this.timeFigureTarget.textContent = this.timeSpan(neutralCount)
        this.timeLabelTarget.textContent = "Time Remaining"
      } else {
        // [reference, #66 November] Dec 2029 adds $37.32 and one month.
        // [engineering] with an extra payment the two deltas can differ in sign.
        const interest = this.cent(result.interest) - this.cent(neutral.interest)
        const months = count - neutralCount
        this.comparisonHeadingTarget.textContent = payment >= this.minimumValue
          ? `Paying +${this.money(payment - this.minimumValue)} extra every month`
          : `Paying ${this.money(this.minimumValue - payment)} less than the minimum every month`
        if (covered) this.comparisonHeadingTarget.textContent = "The one-time extra covers the entire balance."
        this.interestFigureTarget.textContent = this.money(Math.abs(interest))
        this.interestLabelTarget.textContent = interest > 0 ? "Additional Interest" : "Interest Savings"
        this.timeFigureTarget.textContent = this.timeSpan(Math.abs(months))
        this.timeLabelTarget.textContent = months > 0 ? "Additional Time" : "Time Savings"
      }
      // [engineering] the comparison needs a paying neutral (minimum) plan;
      // against a never-paying one the savings figures are meaningless.
      this.comparisonBlockTarget.hidden = neutral.status !== "paid_off"

      // A final installment can be smaller than the scheduled payment.
      // Only principal and accrued interest are owed, excluding escrow.
      this.remainingTotalTarget.textContent = this.money(this.principalValue + result.interest)
      this.principalFigureTarget.textContent = this.money(this.principalValue)
      this.interestFigureTotalTarget.textContent = this.money(result.interest)
    } else {
      // [reference, captured 2026-12-01] the never state: "We can't
      // estimate a payoff date for this payment amount." in place of the
      // date, the payment hint swaps to "$40.00 is less than your
      // estimated monthly interest.", the rate note reads "The 6%
      // interest rate on your loan will increase your debt by $48.76 per
      // month. Paying less than this amount means your loan will never be
      // fully paid." (the figure is the exact interest rounded up to the
      // cent plus one cent), and the totals keep their labels with a bare
      // "$".
      this.monthTarget.value = ""
      this.payableBlockTarget.hidden = true
      this.noPayoffTarget.hidden = false
      // [engineering] at a 0% rate the exact interest is 0 and the note
      // would read "increase your debt by $0.01"; the debt never grows at
      // 0%, so the note stays hidden (the "can't estimate" line still
      // shows).
      if (exactInterest > 0) {
        const figure = Math.ceil(exactInterest / 10) * 10 + 10
        this.neverNoteTarget.textContent =
          `The ${this.rateValue}% interest rate on your loan will increase your debt by ` +
          `${this.money(figure)} per month. Paying less than this amount means your loan will never be fully paid.`
        this.neverNoteTarget.hidden = false
      } else {
        this.neverNoteTarget.hidden = true
      }
      if (this.hasPaymentHintTarget) {
        this.paymentHintTarget.textContent = `${this.money(payment)} is less than your estimated monthly interest.`
      }
      this.comparisonBlockTarget.hidden = true
      this.remainingTotalTarget.textContent = "$"
      this.principalFigureTarget.textContent = "$"
      this.interestFigureTotalTarget.textContent = "$"
    }

    const changed = payment !== this.defaultPaymentValue || extraApplied !== 0
    this.originalPayoffTarget.hidden = !changed
    this.resetTarget.hidden = !changed
  }

  // Close and Reset discard the preview. Keep focus on the edited field
  // until click so blur cannot move the action between press and release.
  holdFocus(event) {
    if (event.button === 0 && this.element.contains(document.activeElement)) {
      event.preventDefault()
    }
  }

  reset() {
    this.pendingMonth = false
    this.typingMonth = false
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

  setInputError(input, error, invalid) {
    if (invalid) input.setAttribute("aria-invalid", "true")
    else input.removeAttribute("aria-invalid")
    error.hidden = !invalid
  }

  parseMoney(text) {
    // Accept only the plain and dollar/grouping notation this simulator
    // already displays. Do not strip letters into a different payment.
    const input = text.trim()
    if (!/^(?:\$\s*)?(?:(?:\d+|\d{1,3}(?:,\d{3})+)(?:\.\d*)?|\.\d+)$/.test(input)) return null
    const milliunits = Math.round(Number(input.replace(/[$,\s]/g, "")) * 1000)
    return Number.isSafeInteger(milliunits) ? milliunits : null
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
