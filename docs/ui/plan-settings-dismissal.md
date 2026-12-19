# Plan settings and Fresh Start dismissal

This guide records current Budgetify desktop behavior for [#71 DLG-07](https://github.com/patricklinpl/budgetify/issues/71) and the Plan Settings cancel case in [#54](https://github.com/patricklinpl/budgetify/issues/54). Plan Settings is a page with a form. Fresh Start is a separate confirmation on that page. Their Cancel controls do different things.

| Control | What happens | What survives |
| --- | --- | --- |
| **Cancel** inside the Fresh Start confirmation | Closes the confirmation and stays on Plan Settings. Focus goes back to the Fresh Start button. | Unsaved Plan Settings edits remain on the page. No fresh plan is created, the original is not archived, and the settings are not saved. |
| **Escape** inside the Fresh Start confirmation | Closes the confirmation and returns focus to Fresh Start. Clicking the backdrop instead leaves the confirmation open. | The same settings draft remains on the page after Escape. Neither Escape nor a backdrop click confirms Fresh Start. |
| **Cancel** beside Save settings | Leaves Plan Settings and returns to the current plan. | The saved settings remain. A new visit to Plan Settings shows the saved name and date format, not the draft. |

Fresh Start initially focuses **Cancel** and names the saved plan in its title, even when the settings form contains a different, unsaved name. Its Cancel button is in a native `method="dialog"` form so it can close the confirmation without submitting Fresh Start even when the shared dialog controller is disconnected. **Create fresh plan** is the separate confirmation action; **Save settings** submits the settings form. See the [Plan Settings view](../../app/views/users/budgets/settings.html.erb) and the [shared dialog controller](../../app/javascript/controllers/dialog_controller.js).

## Evidence

- [Plan Settings tests](../../test/system/plan_settings_test.rb) cover cancelling a name change, cancelling Fresh Start without creating a plan, confirming Fresh Start separately, and cancelling the open confirmation without its controller connected.
- [Live overlay test](../../test/system/dialog_overlay_live_test.rb) covers Fresh Start in a short desktop window and verifies that Cancel remains visible and closes it.
- On Budgetify revision `a9cb589`, a desktop Chromium check used one synthetic plan with a checking account. It typed a different name and chose a different date format, entered Fresh Start, clicked the backdrop, pressed Escape, reopened Fresh Start, and clicked its Cancel. The draft stayed in the form. No settings or Fresh Start form was submitted, and the saved name, date format, plan count, and checking balance stayed unchanged. After using the settings page's Cancel and revisiting Plan Settings, both fields matched their saved values again.

This is a dismissal guide, not a list of what Fresh Start carries forward. It does not claim YNAB parity or cover mobile, assistive technology, or all keyboard paths. See [app-shell dialog dismissal](app-shell-dismissal.md) for Display Options, Hide Amounts, and Keyboard Shortcuts.
