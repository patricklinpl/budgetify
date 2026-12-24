import { Controller } from "@hotwired/stimulus"

const NON_TEXT_INPUTS = [ "button", "submit", "reset", "checkbox", "radio", "file", "image", "color", "range" ]

// Visible, enabled and still in the document.
function focusable(el) {
  return !!el && el.isConnected && !el.disabled && !el.hidden && el.getClientRects().length > 0
}

// Dialogs whose primary action has a consequence: focus starts on the safe action.
function cautious(dialog) {
  return dialog.classList.contains("dialog--destructive") ||
    dialog.classList.contains("dialog--warning") ||
    dialog.getAttribute("role") === "alertdialog"
}

// Modal dialogs on the native <dialog> element (DLG-01, DLG-07, DLG-08).
// showModal() makes everything outside inert, so focus is trapped; Escape
// closes only the top-most dialog, so cancelling a warning never cancels the
// editor beneath it. Backdrop policy is explicit per dialog:
//   data-dialog-backdrop="dismiss" closes on backdrop click, "block" ignores it.
// Dismissal never runs a side effect: it emits dialog:dismiss and restores focus.
export default class extends Controller {
  static targets = [ "confirm" ]

  // Marks the controller as live so tests (and failure logs) can tell a
  // click before JS connected from a click that was ignored afterwards.
  connect() {
    this.element.dataset.dialogReady = "true"
    // A server redirect can ask for a dialog to be open on arrival (Manage Views after a delete).
    const id = this.element.dataset.dialogOpenOnLoad
    const dialog = id && document.getElementById(id)
    if (dialog && !dialog.open) dialog.showModal()
  }

  open(event) {
    const dialog = document.getElementById(event.currentTarget.dataset.dialogId)
    if (!dialog) return
    dialog.returnFocusTo = event.currentTarget
    dialog.showModal()
    // data-open-panel: unfold a <details> panel inside the dialog (the toolbar Edit View shortcut).
    const panelSelector = event.currentTarget.dataset.openPanel
    if (panelSelector) dialog.querySelector(panelSelector)?.setAttribute("open", "")
    this.initialFocus(dialog)?.focus()
  }

  // Where focus lands when a dialog opens (Enter/destructive safety):
  //   1. an [autofocus] element, when the dialog names one;
  //   2. the first visible field (choosing a value never confirms anything);
  //   3. in a cautious dialog (destructive, warning or alertdialog) the safe
  //      action, the [data-dialog-close] button, so Enter or Space on open
  //      dismisses instead of confirming;
  //   4. otherwise the first action that is not the close button.
  initialFocus(dialog) {
    const autofocus = [ ...dialog.querySelectorAll("[autofocus]") ].find(focusable)
    if (autofocus) return autofocus
    const field = [ ...dialog.querySelectorAll("input:not([type=hidden]), select, textarea") ].find(focusable)
    if (field) return field
    const buttons = [ ...dialog.querySelectorAll("button") ].filter(focusable)
    const safe = buttons.find((b) => b.hasAttribute("data-dialog-close"))
    if (cautious(dialog) && safe) return safe
    return buttons.find((b) => !b.hasAttribute("data-dialog-close")) || safe
  }

  // Cancel or Close buttons: no side effects.
  dismiss(event) {
    this.closeDialog(event.currentTarget.closest("dialog"), "cancel")
  }

  // Cancel inside an inline <details> panel (Manage Views delete confirmation): fold it, no side effect.
  collapse(event) {
    const panel = event.currentTarget.closest("details")
    if (!panel) return
    panel.open = false
    panel.querySelector("summary")?.focus()
  }

  // Primary action: emits the choice; features own what happens next.
  confirm(event) {
    const dialog = event.currentTarget.closest("dialog")
    dialog.dispatchEvent(new CustomEvent("dialog:confirm", { bubbles: true, detail: { action: event.currentTarget.dataset.action } }))
    this.closeDialog(dialog, "confirm")
  }

  // Opt in on dialog:dismiss so a later Done cannot save a discarded draft.
  resetForm(event) {
    event.currentTarget.querySelector("form")?.reset()
  }

  // Native Escape: the browser closes the dialog; we only report and restore focus.
  cancelEvent(event) {
    event.preventDefault()
    this.closeDialog(event.currentTarget, "escape")
  }

  backdrop(event) {
    const dialog = event.currentTarget
    if (event.target !== dialog) return
    if (dialog.dataset.dialogBackdrop === "dismiss") this.closeDialog(dialog, "backdrop")
  }

  closeDialog(dialog, reason) {
    if (!dialog.open) return
    dialog.close()
    dialog.dispatchEvent(new CustomEvent("dialog:dismiss", { bubbles: true, detail: { reason } }))
    this.status(`${dialog.dataset.dialogName || "Dialog"} closed (${reason})`)
    this.restoreFocus(dialog)
  }

  // Focus goes back to the opener. When the opener can no longer take focus
  // (it was a menu item and the menu has closed, or it was removed), it goes to
  // the trigger of the menu that held it, so focus never falls to <body>.
  restoreFocus(dialog) {
    const opener = dialog.returnFocusTo
    if (!opener) return
    const menuTrigger = opener.closest?.("[data-controller~=menu]")?.querySelector("[data-menu-target=trigger]")
    const target = [ opener, menuTrigger ].find(focusable)
    if (target) target.focus()
  }

  // Keep Tab and Shift+Tab cycling inside the dialog (explicit trap on top of
  // the inert background, so focus never lands on the browser chrome).
  trap(event) {
    const dialog = event.currentTarget
    if (event.key === "Enter") { this.guardEnter(event, dialog); return }
    if (event.key !== "Tab") return
    const focusable = [ ...dialog.querySelectorAll("a[href], button:not([disabled]):not([hidden]), input:not([disabled]), select:not([disabled]), textarea:not([disabled])") ]
      .filter((el) => el.offsetParent !== null)
    if (focusable.length === 0) return
    const first = focusable[0]
    const last = focusable[focusable.length - 1]
    if (event.shiftKey && document.activeElement === first) { event.preventDefault(); last.focus() }
    else if (!event.shiftKey && document.activeElement === last) { event.preventDefault(); first.focus() }
  }

  // Enter/destructive safety: in a destructive dialog, Enter in a one-line
  // field never submits the form (implicit submission would press the
  // destructive button). The destructive action needs its own button press.
  guardEnter(event, dialog) {
    if (event.isComposing || !dialog.classList.contains("dialog--destructive")) return
    const target = event.target
    if (target.tagName === "INPUT" && !NON_TEXT_INPUTS.includes(target.type)) event.preventDefault()
  }

  // DLG-02: confirm stays disabled until every required choice is made.
  gate(event) {
    const dialog = event.currentTarget.closest("dialog")
    const ok = [ ...dialog.querySelectorAll("[required]") ].every((el) => el.value.trim() !== "")
    const button = dialog.querySelector("[data-dialog-confirm]")
    if (button) button.disabled = !ok
  }

  status(text) {
    const live = document.getElementById("dialog-status")
    if (live) live.textContent = text
  }
}
