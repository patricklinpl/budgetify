import { Controller } from "@hotwired/stimulus"

// #58, #412: the target page offers Weekly, Monthly, Yearly and Custom. Every
// part is visible without JavaScript and the server reads only the parts of
// the chosen cadence. Here the parts that do not belong to the choice are
// hidden and disabled, so they are not submitted or validated. A part names
// its cadence (data-cadence), the Custom choices it belongs to (data-modes),
// and what else it needs (data-needs: "date" or "repeat").
export default class extends Controller {
  static targets = [ "part" ]

  connect() {
    this.toggle()
  }

  checked(name) {
    return this.element.querySelector(`input[name='target[${name}]']:checked`)?.value
  }

  toggle() {
    const cadence = this.checked("cadence") || "monthly"
    const customMode = this.checked("custom_mode") || "set_aside"
    const hasDate = this.element.querySelector("input[name='target[custom_has_date]']")?.checked
    const repeat = this.element.querySelector("input[name='target[repeat]']")?.checked
    this.partTargets.forEach((part) => {
      let active = part.dataset.cadence === cadence
      if (active && part.dataset.modes) active = part.dataset.modes.split(" ").includes(customMode)
      if (active && part.dataset.needs === "date") active = customMode !== "balance" || hasDate
      if (active && part.dataset.needs === "repeat") active = repeat
      part.hidden = !active
      part.querySelectorAll("input, select").forEach((input) => {
        input.disabled = !active
        if (input.hasAttribute("data-required")) input.required = active
      })
    })
    const label = this.element.closest("form")?.querySelector("[data-target-cadence-label]")
    if (label) label.textContent = this.labelFor(cadence, customMode)
    this.element.dispatchEvent(new Event("input", { bubbles: true }))
  }

  labelFor(cadence, customMode) {
    if (cadence === "weekly") return "Set aside every week"
    if (cadence === "yearly") return this.checked("yearly_mode") === "refill" ? "Refill up to each year" : "Set aside every year"
    if (cadence === "custom") return { set_aside: "Set aside", fill_up: "Fill up to", balance: "Have a balance of" }[customMode]
    return this.checked("mode") === "refill" ? "Refill up to each month" : "Set aside every month"
  }
}
