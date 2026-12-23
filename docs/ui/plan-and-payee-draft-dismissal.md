# Plan and payee draft dismissal

This guide records Budgetify desktop behavior for [#71 DLG-07](https://github.com/patricklinpl/budgetify/issues/71). In these four dialogs, a backdrop click does nothing. **Cancel** and **Escape** close the dialog and return focus to the control that opened it. They do not save the draft.

| Dialog | Reopening on the same page | Reopening after reload |
| --- | --- | --- |
| **New View** | The typed name and checked categories are still there. No view was created. | The name is blank and categories are unchecked. |
| **Add Category** or **Add Category Group** | The typed name is still there. No category or group was created, and existing assignments are unchanged. | The name is blank. |
| **Combine Payees** | The selected payees and typed destination remain. No payees are combined and no transactions are moved. If you change the selection, check the destination field before confirming: the list updates but the typed destination can still be there. | Selection is cleared. After you reselect payees, the destination starts with the first payee in the selected list rather than the previous draft. |

The [browser tests](../../test/system/draft_dialog_dismissal_system_test.rb) use synthetic data to compare saved views and category membership, categories/groups, an assignment, the account, payees, transactions, and sync cursors. They check visible drafts and focus separately from saved state. The separate commit actions still work as tested by [Saved Views](../../test/system/saved_views_system_test.rb), [Category Creation](../../test/system/category_creation_system_test.rb), and [Combine Payees](../../test/system/payees_combine_system_test.rb).

Earlier YNAB captures observed that Cancel created no new [view](../../fixtures/undocumented/views/saved_view/new_view_cancel.json), [category](../../fixtures/undocumented/categories/add_category/cancel.json), or [category group](../../fixtures/undocumented/categories/add_group/cancel.json). Those captures did not check draft retention, backdrop, Escape, or focus. The [Combine Payees capture](../../fixtures/undocumented/payees/combine/combine_two_payees.json) covers a confirmed combine, not what survives dismissal. This guide does not establish parity for those unobserved paths or mobile behavior.
