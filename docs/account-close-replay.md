# Posted transaction replay after closing a cash account (#491)

This note records the existing behavior. It does not change what Close, Undo,
Redo, or Reopen does. A closed account still exists; a deleted account is a
separate case. The deleted-payee guard in [#548](https://github.com/patricklinpl/budgetify/pull/548)
is unchanged.

## Observed web behavior, December 20, 2026

The reference used one unlinked Cash account in a disposable synthetic YNAB
plan. The Budgetify comparison used synthetic Cash accounts on revision
`c08763f5c6082afe847ab4ff735d2ada6fab0a3f`, in a local running app with
Chromium. These are ordinary posted expenses, without splits, transfers, or
schedules. The two tabs in each cross-tab case used the same login.

| Case | YNAB web [reference] | Budgetify web [verified] |
| --- | --- | --- |
| In tab A, post and delete a $23.45 expense. Tab B sees $0.00 and closes the account. Press Undo in A. | The expense returns. A fresh read in B shows a closed account with a working balance of -$23.45 and Add Transaction disabled. | With B open before the step was recorded, Undo restores the expense in the still-closed account at -$23.45. |
| In tab A, post a $34.56 expense and Undo its creation. Tab B sees $0.00 and closes the account. Press Redo in A. | The expense returns. A fresh read in B shows a closed account at -$34.56. With the tab aware the account was closed, Undo removes the restored expense and Redo restores it again. | With B open before the step was recorded, Redo restores the expense at -$34.56 without reopening. A fresh read shows the expense and no Add Transaction control. |
| In one tab, post a $45.67 expense, Undo its creation, then close the same $0.00 account. | Close replaces the transaction Redo with a new Undo step. Undo of Close reopens at $0.00 without restoring the expense; Redo closes at $0.00. | Close records no Undo step. Normal in-app navigation preserves the old transaction Redo; using it restores the expense into the still-closed account at -$45.67. |

**Fresh-load limit [Budgetify verified]:** If B starts a fresh full-page load
under the same login *after* A has made an Undo or Redo step, the existing
page-load reset clears the old stack. In the $34.56 case the button in A still
looked enabled, but pressing it said there was nothing to redo. The account
remained closed at $0.00. Opening B before making the step distinguishes the
successful cross-tab test from this control. A fresh YNAB tab was observed to
have no Undo/Redo history of its own; the effect of opening a new YNAB tab on
an already-open tab's history was not separately tested.

## Budgetify decision [engineering]

Preserve [#405](https://github.com/patricklinpl/budgetify/issues/405) and its
[verified implementation](https://github.com/patricklinpl/budgetify/pull/438):
Close does not record an Undo step; Reopen is the explicit account action.
An existing, otherwise valid posted step is not refused merely because its
account is closed. If replay restores an expense, its amount affects the
closed account's balance without reopening it. This matches the two tested
cross-tab cases, not YNAB's same-tab Close/Undo sequence. Do not treat a $0.00
balance after Close as an invariant that later replay must preserve.

The existing adjustment control is the
`[engineering] an older Undo step on the account still works after it is closed` test in
[`account_on_budget_adjust_close_test.rb`](../test/integration/account_on_budget_adjust_close_test.rb).
The local transaction comparison used four temporary Chromium scenarios
(cross-tab Undo, cross-tab Redo, same-tab Close, and fresh-load reset; 66
assertions). The temporary probe was not added to the app. No claim is made
about other account types, deleted references, schedules, split/transfer or
bulk replay, API clients, mobile, other sign-ins, or devices. No reference
account identifier, link, or raw artifact is included here.
