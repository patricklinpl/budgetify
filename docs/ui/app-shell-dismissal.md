# App-shell dialog dismissal

This guide records current Budgetify desktop behavior for the app-shell portion of [#71 DLG-07](https://github.com/patricklinpl/budgetify/issues/71). For transaction warnings and register actions, see [Register editor and dialog dismissal](register-dismissal.md).

| Surface | How it closes | What stays unchanged |
| --- | --- | --- |
| **Display Options** from the plan menu | Cancel, the Close button, Escape or a backdrop click closes the dialog. Focus returns to the plan menu button; the menu stays closed. | Theme, Progress Bars and Balance Style keep their applied settings. A choice made in the dialog is a draft until Apply. Reopening starts from the applied settings, not the discarded draft. |
| **Hide Amounts** from the plan menu | Cancel or Escape closes the warning. A backdrop click is ignored. Focus returns to the plan menu button; the menu stays closed. | Dismissal does not turn on masking or change recorded amounts. Continue turns on masking for this browser. When masking is on, the plan menu offers Unhide Amounts without another warning. |
| **Keyboard Shortcuts** from the sidebar | Close, Escape or a backdrop click closes the help. Focus returns to Keyboard Shortcuts. | The current page and saved plan data stay unchanged. This implementation is a read-only native modal, not the non-modal preview used to test the shared reference-panel primitive. |

Display Options and Hide Amounts are separate plan-menu actions. Closing either does not submit a plan form. The [display choices controller](../../app/javascript/controllers/display_options_controller.js) reads applied choices each time it opens the dialog and writes browser preferences on Apply. The [amount visibility controller](../../app/javascript/controllers/amount_privacy_controller.js) changes the browser's masking setting on Continue or Unhide, not when the warning closes. The [shared dialog controller](../../app/javascript/controllers/dialog_controller.js) applies each dialog's backdrop setting and returns focus.

## Evidence

- [Display Options and Hide Amounts checks](../../test/system/display_options_system_test.rb) cover Cancel, Escape, Apply and Continue, applied preferences across a reload, and restoring amounts with Unhide.
- [Keyboard Shortcuts checks](../../test/system/keyboard_shortcuts_help_test.rb) cover Close, Escape, focus, and remaining on the same plan or register page. A separate 390px check verifies that the help fits; it does not establish mobile dismissal behavior.
- [Shared dialog checks](../../test/system/dialog_primitives_system_test.rb) verify that backdrop handling differs between dismissible dialogs and dialogs that block it.

On Budgetify revision `796a9f6`, six focused Chromium tests passed (213 assertions). A separate desktop check (26 assertions) used real backdrop clicks on all three surfaces and checked that discarded display choices reset on reopen, the warning stays open on backdrop click, focus returns on dismissal, and preferences, the synthetic account balance, and the sync cursor stay unchanged. This is not a YNAB parity result or a verdict on assistive technologies or the full keyboard matrix.
