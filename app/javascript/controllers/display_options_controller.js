import { Controller } from "@hotwired/stimulus"

// #59 VIEW-04: Display Options. Theme (Default, Dark, Match System), Progress
// Bars (On, Off; the DISPLAY-BARS-01 setting) and Balance Style (Default,
// Differentiate Without Color). The radios are only a draft: nothing changes
// until Apply, so Cancel, Escape and the close button leave every setting as
// it was. Choices are remembered per browser in localStorage [engineering],
// and layouts/_display_preferences_head applies them before first paint.
// Display only: no amount, total or saved record depends on them.
export const KEYS = { theme: "budgetify.theme", bars: "budgetify.tableBars", balance: "budgetify.balanceStyle" }
const DARK_QUERY = "(prefers-color-scheme: dark)"

function read(key) {
  try { return window.localStorage.getItem(key) } catch (e) { return null }
}

function write(key, value) {
  try { window.localStorage.setItem(key, value) } catch (e) { /* private mode: applies to this page only */ }
}

export function currentChoices() {
  const theme = read(KEYS.theme)
  return {
    theme: [ "light", "dark", "system" ].includes(theme) ? theme : "light",
    bars: read(KEYS.bars) === "off" ? "off" : "on",
    balance: read(KEYS.balance) === "alternative" ? "alternative" : "default"
  }
}

export function applyChoices({ theme, bars, balance }) {
  const root = document.documentElement
  const dark = theme === "dark" || (theme === "system" && window.matchMedia(DARK_QUERY).matches)
  root.setAttribute("data-theme-choice", theme)
  root.setAttribute("data-theme", dark ? "dark" : "light")
  root.setAttribute("data-table-bars", bars)
  if (balance === "alternative") root.setAttribute("data-balance-style", "alternative")
  else root.removeAttribute("data-balance-style")
  // The grid's own Progress bars checkbox follows the same setting.
  document.querySelectorAll("[data-action~='data-table#toggleBars']").forEach((box) => { box.checked = bars === "on" })
}

export default class extends Controller {
  static targets = [ "theme", "bars", "balance" ]

  connect() {
    // Match System follows the operating system while the page is open.
    this.media = window.matchMedia(DARK_QUERY)
    this.onSystemChange = () => { if (currentChoices().theme === "system") applyChoices(currentChoices()) }
    this.media.addEventListener("change", this.onSystemChange)
    applyChoices(currentChoices())
  }

  disconnect() {
    this.media.removeEventListener("change", this.onSystemChange)
  }

  // Put before dialog#open on the trigger: the radios show the saved choices,
  // and the checked theme takes the opening focus.
  open() {
    const choices = currentChoices()
    for (const [ name, targets ] of [ [ "theme", this.themeTargets ], [ "bars", this.barsTargets ], [ "balance", this.balanceTargets ] ]) {
      targets.forEach((radio) => {
        radio.checked = radio.value === choices[name]
        radio.toggleAttribute("autofocus", name === "theme" && radio.checked)
      })
    }
  }

  // dialog:confirm from Apply.
  apply() {
    const picked = (targets, fallback) => targets.find((radio) => radio.checked)?.value || fallback
    const choices = currentChoices()
    const next = {
      theme: picked(this.themeTargets, choices.theme),
      bars: picked(this.barsTargets, choices.bars),
      balance: picked(this.balanceTargets, choices.balance)
    }
    write(KEYS.theme, next.theme)
    write(KEYS.bars, next.bars)
    write(KEYS.balance, next.balance)
    applyChoices(next)
    const status = document.getElementById("display-status")
    if (status) status.textContent = "Display options applied."
  }
}
