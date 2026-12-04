import { Controller } from "@hotwired/stimulus"

// Debt Payment Target editor (#66 LOAN-08 Slice D): the payoff date and the
// monthly payment recompute each other in-page, and the summary block and
// the comparison line follow either change. Nothing persists until Save
// Target submits the form.
// [reference, captured 2026-12-01] the math is YNAB's closed-form
// fractional-count formula, identical to LoanPayoff on the server and to
// the payoff simulator: date -> amount solves n = e*t/(1-(1+e)^-N) at N =
// months from the first payment month to the payoff month inclusive and
// rounds UP to the cent (Jun 2029 -> $340.31, Dec 2028 -> $415.86 at 9750 @
// 6%); amount -> date projects forward and ceils ($400 -> Feb 2029).
export default class extends Controller {
  static targets = [
    "amount", "dateButton", "dateLabel", "picker", "yearLabel", "payoffField",
    "warning", "summaryMinimum", "summaryTime", "summaryRemaining", "summaryPrincipal",
    "summaryInterest", "comparisonBlock", "comparisonHeading", "interestFigure", "interestLabel",
    "timeFigure", "timeLabel", "feesNote"
  ]
  static values = {
    principal: Number, rate: Number, minimum: Number, escrow: Number,
    firstMonth: String, payoffMonth: String,
    warningFigure: Number, exactInterest: Number
  }

  connect() {
    this.pickerYear = Number(this.payoffMonthValue.slice(0, 4))
    this.updateSummary()
  }

  togglePicker() {
    this.pickerYear = Number(this.payoffMonthValue.slice(0, 4))
    this.renderYear()
    this.pickerTarget.hidden = !this.pickerTarget.hidden
  }

  prevYear() { this.pickerYear -= 1; this.renderYear() }
  nextYear() { this.pickerYear += 1; this.renderYear() }

  renderYear() {
    this.yearLabelTarget.textContent = this.pickerYear
    const first = new Date(this.firstMonthValue + "T00:00:00")
    this.pickerTarget.querySelectorAll("[data-debt-target-month-param]").forEach((button) => {
      const month = Number(button.dataset.debtTargetMonthParam)
      const disabled = this.pickerYear < first.getFullYear() ||
        (this.pickerYear === first.getFullYear() && month < first.getMonth() + 1)
      button.disabled = disabled
      button.classList.toggle("debt-target__month--selected",
        `${this.pickerYear}-${String(month).padStart(2, "0")}` === this.payoffMonthValue)
    })
  }

  pickMonth(event) {
    const month = String(event.params.month).padStart(2, "0")
    this.payoffMonthValue = `${this.pickerYear}-${month}`
    this.pickerTarget.hidden = true
    this.dateLabelTarget.textContent = this.monthYear(this.payoffDate())
    this.payoffFieldTarget.value = this.payoffMonthValue
    // [reference, captured 2026-12-01] picking a date recomputes the amount.
    const n = this.paymentForMonths(this.monthsToPayoff())
    if (n > 0) this.amountTarget.value = (n / 1000).toFixed(2)
    this.updateSummary()
  }

  amountChanged() {
    const payment = this.parseMoney(this.amountTarget.value)
    if (payment === null || payment <= 0) return
    // [reference] editing the amount recomputes the payoff date.
    const result = this.project(this.principalValue, this.rateValue / 100 / 12, payment - this.escrowValue)
    // [reference, captured 2026-12-01] the payoff date clears at or below
    // the exact unrounded monthly interest (equality included); the save
    // stores no date and the editor warns (see updateSummary).
    if (this.neverPays(payment) || result.status !== "paid_off") {
      this.dateLabelTarget.textContent = ""
      this.payoffFieldTarget.value = ""
      this.updateSummary()
      return
    }
    const first = new Date(this.firstMonthValue + "T00:00:00")
    const payoff = new Date(first.getFullYear(), first.getMonth() + Math.ceil(result.c) - 1, 1)
    this.payoffMonthValue = this.yearMonth(payoff)
    this.dateLabelTarget.textContent = this.monthYear(payoff)
    this.payoffFieldTarget.value = this.payoffMonthValue
    this.updateSummary()
  }

  monthsToPayoff() {
    const first = new Date(this.firstMonthValue + "T00:00:00")
    const payoff = this.payoffDate()
    return (payoff.getFullYear() - first.getFullYear()) * 12 +
      (payoff.getMonth() - first.getMonth()) + 1
  }

  payoffDate() {
    return new Date(this.payoffMonthValue + "-01T00:00:00")
  }

  updateSummary() {
    const payment = this.parseMoney(this.amountTarget.value)
    if (payment === null || payment <= 0) return
    const e = this.rateValue / 100 / 12
    const result = this.project(this.principalValue, e, payment - this.escrowValue)
    if (this.neverPays(payment)) {
      // [reference, captured 2026-12-01] a payment at or below the exact
      // monthly interest shows the warning verbatim and the summary
      // degenerates: Time Remaining "-1 months", Remaining to Pay /
      // Principal / Interest $0.00, the comparison lines vanish, and Save
      // still submits. The figure is the exact interest rounded up to the
      // cent plus one cent ($48.76 at 9750 @ 6%, $56.89 at 9750 @ 7%),
      // computed server-side in exact decimal arithmetic - this settles
      // the earlier one-cent deviation note.
      this.warningTarget.textContent =
        `The ${this.rateValue}% interest rate on your loan will increase your debt by ` +
        `${this.money(this.warningFigureValue)} per month. ` +
        `Paying less than this amount means your loan will never be fully paid.`
      this.warningTarget.hidden = false
      this.summaryMinimumTarget.textContent = this.money(this.minimumValue)
      this.summaryTimeTarget.textContent = "-1 months"
      this.summaryRemainingTarget.textContent = this.money(0)
      this.summaryPrincipalTarget.textContent = this.money(0)
      this.summaryInterestTarget.textContent = this.money(0)
      this.comparisonBlockTarget.hidden = true
      this.feesNoteTarget.hidden = true
      return
    }
    this.warningTarget.hidden = true

    this.summaryMinimumTarget.textContent = this.money(this.minimumValue)
    this.summaryTimeTarget.textContent = this.editorTimeSpan(this.monthsToPayoff() - 1)
    this.summaryRemainingTarget.textContent = this.money(Math.round((payment - this.escrowValue) * result.c))
    this.summaryPrincipalTarget.textContent = this.money(this.principalValue)
    this.summaryInterestTarget.textContent = this.money(result.interest)

    // [reference] header comparison against the minimum: "Paying +$100.00
    // extra every month / $243.34 Interest Savings / 9 months Time Savings"
    // (400 vs 300 at 9750 @ 6%). [reference, captured 2026-12-01] below
    // the minimum: "Paying -$243.11 less than minimum every month /
    // $69,761.28 Additional Interest / 115 years Additional Time" plus the
    // fees note. [engineering] the at-minimum wording mirrors the payoff
    // simulator (unobserved here).
    const neutral = this.project(this.principalValue, e, this.minimumValue - this.escrowValue)
    // [engineering] the comparison needs a paying neutral (minimum) plan;
    // against a never-paying one the savings figures are meaningless
    // (mirrors the payoff simulator).
    this.comparisonBlockTarget.hidden = neutral.status !== "paid_off"
    if (neutral.status !== "paid_off") return
    const neutralCount = Math.ceil(neutral.c)
    const count = Math.ceil(result.c)
    if (payment === this.minimumValue) {
      this.comparisonHeadingTarget.textContent = "Paying the minimum every month"
      this.interestFigureTarget.textContent = this.money(neutral.interest)
      this.interestLabelTarget.textContent = "Interest Remaining"
      this.timeFigureTarget.textContent = this.timeSpan(neutralCount)
      this.timeLabelTarget.textContent = "Time Remaining"
      this.feesNoteTarget.hidden = true
    } else if (payment > this.minimumValue) {
      this.comparisonHeadingTarget.textContent =
        `Paying +${this.money(payment - this.minimumValue)} extra every month`
      this.interestFigureTarget.textContent = this.money(this.cent(neutral.interest) - this.cent(result.interest))
      this.interestLabelTarget.textContent = "Interest Savings"
      this.timeFigureTarget.textContent = this.timeSpan(neutralCount - count)
      this.timeLabelTarget.textContent = "Time Savings"
      this.feesNoteTarget.hidden = true
    } else {
      this.comparisonHeadingTarget.textContent =
        `Paying -${this.money(this.minimumValue - payment)} less than minimum every month`
      this.interestFigureTarget.textContent = this.money(this.cent(result.interest) - this.cent(neutral.interest))
      this.interestLabelTarget.textContent = "Additional Interest"
      this.timeFigureTarget.textContent = this.timeSpan(count - neutralCount)
      this.timeLabelTarget.textContent = "Additional Time"
      this.feesNoteTarget.hidden = false
    }
  }

  // [reference, captured 2026-12-01] the never state triggers at or below
  // the exact unrounded monthly interest, equality included (48.75 warns
  // at 9750 @ 6% while 48.76 projects; 56.87 warns at 7% while 56.88
  // projects). The server computes the exact decimal interest; the value
  // normalizes to 0.001 milliunits to absorb float representation, and
  // the half-epsilon never flips an integer-milliunit payment.
  neverPays(payment) {
    const exact = Math.round(this.exactInterestValue * 1000) / 1000
    return payment - this.escrowValue <= exact + 0.005
  }

  // The reference solver: exact fractional count, no iteration. t
  // principal, e monthly rate, n payment, i final balance (0).
  project(t, e, n) {
    const i = 0
    if (i === t) return { status: "paid_off", c: 0, interest: 0 }
    const r = Math.round(t * e)
    if (n >= t + r) return { status: "paid_off", c: 1, interest: r }
    if (n <= 0) return { status: "infinite", c: 0, interest: 0 }
    if (e === 0) return { status: "paid_off", c: (t - i) / n, interest: 0 }
    const o = n - i * e, a = n - t * e
    if (a === 0) return { status: "constant", c: 0, interest: 0 }
    if (a < 0) return { status: "infinite", c: 0, interest: 0 }
    const c = Math.log(o / a) / Math.log(1 + e)
    return { status: "paid_off", c: c, interest: Math.round(c * n - (t - i)) }
  }

  // [reference, captured 2026-12-01] the solved payment rounds UP to the
  // cent; the forward projection of the rounded payment reproduces the
  // reference's interest and remaining totals exactly.
  paymentForMonths(months) {
    const t = this.principalValue
    if (t <= 0 || months <= 0) return 0
    const e = this.rateValue / 100 / 12
    const n = e === 0 ? t / months : e * t / (1 - Math.pow(1 + e, -months))
    return Math.ceil(n / 10) * 10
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

  yearMonth(date) {
    return `${date.getFullYear()}-${String(date.getMonth() + 1).padStart(2, "0")}`
  }

  // [engineering] whole-year spans of a year or more show as years,
  // everything else as months (same rule as the payoff simulator).
  timeSpan(months) {
    const sign = months < 0 ? "-" : ""
    const abs = Math.abs(months)
    if (abs >= 12 && abs % 12 === 0) {
      const years = abs / 12
      return `${sign}${years} ${years === 1 ? "year" : "years"}`
    }
    return `${sign}${abs} ${abs === 1 ? "month" : "months"}`
  }

  // [reference, captured 2026-12-01] the summary's Time Remaining shows
  // whole-year spans as "2 years" and mixed spans as "2 yrs, 6 mos".
  // [engineering] singulars and under-a-year spans follow the same
  // pattern (unobserved).
  editorTimeSpan(months) {
    if (months >= 12 && months % 12 === 0) {
      const years = months / 12
      return `${years} ${years === 1 ? "year" : "years"}`
    }
    if (months >= 12) {
      const years = Math.floor(months / 12)
      const rest = months % 12
      return `${years} ${years === 1 ? "yr" : "yrs"}, ${rest} ${rest === 1 ? "mo" : "mos"}`
    }
    return `${months} ${months === 1 ? "mo" : "mos"}`
  }
}
