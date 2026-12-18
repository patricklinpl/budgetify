# Register editor and dialog dismissal

This is the Budgetify dismissal contract for the register and its transaction editor. It records current Budgetify behavior for [#71 DLG-07](https://github.com/patricklinpl/budgetify/issues/71). It is not a YNAB parity result or a verdict on other Budgetify dialogs.

## Register and editor

| Surface | What closing it leaves in place |
| --- | --- |
| **Save Changes to Reconciled Transaction / Transfer** | Cancel closes the warning, not the transaction editor. The typed values stay in the form, and the saved transaction and balances do not change. Saving still needs a separate confirmation. |
| **Save Changes to Reconciled Transaction** in the split editor | Cancel keeps the split editor and the typed total. It does not save the new total or split lines. |
| **Delete Reconciled Transaction / Transfer?** | Cancel returns to the transaction editor without deleting the transaction. |
| **Move to Account** | Cancel leaves the row selected and in its original account. Focus returns to Move to Account. The chosen destination is an unsaved draft: it still appears if you reopen on the same page, but is empty on a fresh register load. |
| **Categorize** | Cancel leaves the row selected and its saved category unchanged. Focus returns to Categorize. The chosen category is an unsaved draft: it still appears if you reopen on the same page, but is empty on a fresh register load. |
| **Export Transactions** from More | Cancel closes the dialog without a download and preserves the selected rows. Focus returns to More; the More menu stays closed. |
| **Edit Flags** from Flag | Cancel leaves the saved flag names and row selection unchanged. The typed name stays as an unsaved draft if you reopen on the same page; a fresh register load shows the saved name. Escape returns focus to Flag without reopening its menu. |
| **Reconcile** | This is an anchored popover, not a modal. Escape or an outside click closes it without reconciling anything. Escape returns focus to Reconcile. Reopening after an interrupted balance entry starts at the balance question, without the typed amount. |

## Implementation notes

The native modals above use `data-dialog-backdrop="block"`. The [shared dialog controller](../../app/javascript/controllers/dialog_controller.js) handles Escape and explicit Cancel without submitting a form. It closes the top dialog and restores focus to its opener when possible, or to the opener's menu trigger if the menu is no longer visible. Backdrop clicks are ignored for `block` dialogs. This policy does not apply to the Reconcile popover.

A dialog's draft values and the model's saved values are different. The register dialogs can retain form inputs on the same page without sending a write. When changing a dialog, verify both what remains visible after Cancel and what is persisted after a fresh load. Do not rely on dismissal to save or reset form inputs unless that surface explicitly implements it.

## Where to verify

- [Shared dialog checks](../../test/system/dialog_primitives_system_test.rb): top-dialog Escape, blocked vs. dismissible backdrop, and safe focus for warnings.
- [Reconciled-row warning checks](../../test/system/reconciled_row_warning_test.rb): Cancel preserves the typed ordinary or split amount, and the delete warning can be cancelled without leaving the editor.
- [Register selection and export checks](../../test/system/register_selection_system_test.rb): Cancel preserves selection, avoids the CSV download, and restores focus to More.
- [Register Move check](../../test/system/register_move_system_test.rb) and [live overlay checks](../../test/system/dialog_overlay_live_test.rb): Cancel leaves a transaction in its original account, and Escape sends focus back to Flag.
- [Reconcile popover checks](../../test/system/reconcile_prompt_system_test.rb): dismissal does not reconcile rows, and reopening resets a partial balance entry.

On Budgetify revision `b7a8d3f`, seven existing browser suites passed (49 tests, 495 assertions). An additional Chromium check on the same revision exercised Cancel, same-page reopen and fresh reload for Move, Categorize and Edit Flags using synthetic rows. Saved account, category, flag name and sync cursor were unchanged. This does not establish phone layout, screen-reader behavior, or the full keyboard matrix for every surface.
