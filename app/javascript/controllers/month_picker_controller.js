import { Controller } from "@hotwired/stimulus"

const MONTHS = [
  [ "January", "Jan" ], [ "February", "Feb" ], [ "March", "Mar" ],
  [ "April", "Apr" ], [ "May", "May" ], [ "June", "Jun" ],
  [ "July", "Jul" ], [ "August", "Aug" ], [ "September", "Sep" ],
  [ "October", "Oct" ], [ "November", "Nov" ], [ "December", "Dec" ]
]

// #59 VIEW-06 month picker [reference: fixtures/undocumented/views/month_navigation].
// The #71 menu controller owns open/close, focus and keys; this controller owns
// the year panel: one button per month, Previous Year / Next Year steppers, and
// the enabled range. Only months the plan can show are links (first plan month
// through the immediate next month); every other month renders disabled and
// choosing it does nothing. Year stepping
// is bounded to the years that hold an enabled month [engineering: the
// reference does not capture a stepper limit].
export default class extends Controller {
  static targets = [ "panel" ]
  static values = { first: String, current: String, latest: String, selected: String, url: String }

  connect() {
    this.year = Number(this.selectedValue.slice(0, 4))
    this.renderYear()
  }

  // Browsing a year does not select a plan month. When the picker is next
  // opened, restore the displayed month before the menu moves focus inside.
  prepare() {
    const displayedYear = Number(this.selectedValue.slice(0, 4))
    if (!this.panelTarget.hidden || this.year === displayedYear) return
    this.year = displayedYear
    this.renderYear()
  }

  stepYear(offset) {
    this.year += offset
    this.renderYear()
    const steppers = this.panelTarget.querySelectorAll(".shell-month-picker__year-step")
    const sameDirection = steppers[offset < 0 ? 0 : 1]
    const otherDirection = steppers[offset < 0 ? 1 : 0]
    const focusTarget = sameDirection.disabled ? otherDirection : sameDirection
    focusTarget.focus()
  }

  renderYear() {
    const panel = this.panelTarget
    panel.replaceChildren()

    const header = document.createElement("div")
    header.className = "shell-month-picker__year-row"
    const firstYear = Number(this.firstValue.slice(0, 4))
    const latestYear = Number(this.latestValue.slice(0, 4))
    header.append(
      this.stepper("Previous Year", this.year <= firstYear, () => this.stepYear(-1)),
      this.yearLabel(),
      this.stepper("Next Year", this.year >= latestYear, () => this.stepYear(1))
    )
    panel.append(header)

    const grid = document.createElement("div")
    grid.className = "shell-month-picker__months"
    MONTHS.forEach(([ full, short ], index) => {
      const key = `${this.year}-${String(index + 1).padStart(2, "0")}`
      grid.append(this.monthChoice(key, full, short))
    })
    panel.append(grid)
  }

  stepper(label, disabled, action) {
    const button = document.createElement("button")
    button.type = "button"
    button.className = "shell-month-picker__year-step"
    button.setAttribute("role", "menuitem")
    button.textContent = label
    button.disabled = disabled
    if (!disabled) button.addEventListener("click", action)
    return button
  }

  yearLabel() {
    const label = document.createElement("span")
    label.className = "shell-month-picker__year"
    label.textContent = String(this.year)
    return label
  }

  monthChoice(key, full, short) {
    const enabled = key >= this.firstValue && key <= this.latestValue
    const label = `${full} ${this.year}`
    if (enabled) {
      const link = document.createElement("a")
      link.className = "shell-month-picker__month"
      link.setAttribute("role", "menuitem")
      link.href = key === this.currentValue ? this.urlValue : `${this.urlValue}?month=${key}`
      link.textContent = short
      link.setAttribute("aria-label", label)
      if (key === this.selectedValue) link.setAttribute("aria-current", "true")
      return link
    }
    const button = document.createElement("button")
    button.type = "button"
    button.className = "shell-month-picker__month"
    button.setAttribute("role", "menuitem")
    button.textContent = short
    button.setAttribute("aria-label", label)
    button.disabled = true
    return button
  }
}

// end of month picker controller
