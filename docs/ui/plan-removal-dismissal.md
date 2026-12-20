# Plan category and group removal dismissal

This guide records current Budgetify desktop behavior for the populated migration prompts in [#71 DLG-07](https://github.com/patricklinpl/budgetify/issues/71) and [#56](https://github.com/patricklinpl/budgetify/issues/56). It does not cover deletion without a migration prompt, a failed deletion, or undoing a confirmed deletion.

| Control | What stays in place |
| --- | --- |
| **Cancel** inside Delete Category or Delete Category Group | The prompt closes and focus returns to the button that opened it. The editor stays open with the name draft still in the field. No category or group is deleted. No transaction or assignment is moved. |
| **Escape** inside the same prompt | Closes the prompt and returns focus to the same button without saving the draft or carrying out the deletion. |
| **Cancel** beside Save category or Save group | Leaves the edit page and returns to the plan. A new visit to the edit page starts with the saved name and no choice in **Move everything to**. |

If you reopen the prompt on the same edit page, **Move everything to** still shows the replacement you picked. That choice is a draft, not a saved migration. Closing the prompt does not submit it. The delete-and-move button is the separate confirmation action.

The [shared removal view](../../app/views/users/shared/_removal.html.erb) uses a native modal with a blocked backdrop. The [shared dialog controller](../../app/javascript/controllers/dialog_controller.js) closes it on Cancel or Escape and restores focus to its opener.

## Evidence

The [browser regression](../../test/system/plan_removal_dismissal_system_test.rb) opens both prompts with real synthetic transaction history and an assignment. It checks Cancel, same-page reopen, Escape, leaving by the editor's Cancel, and returning to a fresh edit page. It compares the source group, source and destination categories, assignment, transaction, and plan sync cursor before and after dismissal. This verifies Budgetify behavior in desktop Chromium, not YNAB parity or a full accessibility review.
