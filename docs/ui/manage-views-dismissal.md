# Manage Views dismissal

This guide records current Budgetify desktop behavior for the inline delete confirmation in [#71 DLG-03/07](https://github.com/patricklinpl/budgetify/issues/71) and [#59 VIEW-03](https://github.com/patricklinpl/budgetify/issues/59).

| Control | What happens |
| --- | --- |
| **Cancel** beside the inline Delete confirmation | Folds only that row's confirmation and returns focus to the row's Delete control. Manage Views stays open. An unsaved name or category choice in Edit View stays in the editor. |
| **Done** or **Escape** in Manage Views, before confirming a deletion | Closes Manage Views and returns focus to its opener. The selected plan view stays active. If you reopen on the same page, any open editor or pending confirmation stays open, with the draft still in its fields. |
| **A fresh visit to the plan** | Resets the open editor and confirmation. Reopening Edit View shows the saved name and category choices. |

No dismissal action saves the edit, removes the view, or changes a category or assigned amount. **Save** in Edit View submits the edits. **Delete** inside the inline confirmation is a separate action that deletes the saved view, not its categories or amounts. Done does not reverse a deletion that has already been confirmed.

The [browser test](../../test/system/saved_views_system_test.rb) checks focus and the active filtered grid, compares the saved view and its category membership, and verifies that the category, assignment and plan sync cursor are unchanged. The same suite verifies confirmed deletion separately. See the [Manage Views markup](../../app/views/users/budgets/show.html.erb) and [dialog dismissal handling](../../app/javascript/controllers/dialog_controller.js). These checks describe Budgetify in desktop Chromium and do not establish YNAB parity or mobile behavior.
