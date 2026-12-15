# Reconciliation

Source: `ynab_web_undocumented`. Redacted observations of the YNAB web app made with ordinary UI actions on a synthetic test plan. They describe what was observed; they are not an API contract and are not for replaying private calls.

## Delete a reconciled row via selection bar: cancel then confirm

Fixture: [`delete_reconciled/delete_reconciled_row_confirm.json`](delete_reconciled/delete_reconciled_row_confirm.json) · operation `delete_reconciled` · captured 2026-12-15

**Starting state**

AUD Rec 3 +5.00 reconciled.

**UI steps**

1. Check row (first click did not register; second did)
2. Selection bar: Categorize, Flag, More
3. More > Delete
4. Dialog 'Delete Reconciled Transaction?' Cancel
5. Repeat More > Delete > Delete

**Observed result**

Dialog text: 'Deleting a reconciled transaction will bring the reconciliation out of balance.' Cancel kept the row. Confirm removed it; cleared balance 990.00 (995 minus 5).

**After reload**

yes, later reload showed balances after cleanup

**Notes**

REC-05. More menu items seen: Match (disabled), Unmatch (disabled), Duplicate, Make Repeating, Memo..., Move to Account, Export 1 Transaction, Delete. Window contains two sequential delete attempts.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations |

## Change the amount of a reconciled row, see warning, Cancel

Fixture: [`edit_reconciled/edit_amount_warning_cancel.json`](edit_reconciled/edit_amount_warning_cancel.json) · operation `edit_reconciled` · captured 2026-12-15

**Starting state**

AUD Rec 3 +5.00 reconciled.

**UI steps**

1. Open AUD Rec 3 via its category button
2. Change inflow 5.00 to 6
3. Save
4. Warning dialog
5. Cancel in warning
6. Cancel the editor

**Observed result**

Dialog 'Save Changes to Reconciled Transaction': 'Saving your changes to this reconciled transaction may bring your reconciliation out of balance.' with Cancel / Save. Cancel in the warning leaves the editor open with unsaved 6.00; cleared balance stayed 990.00. Cancelling the editor restored 5.00.

**After reload**

not checked

**Notes**

REC-04. Confirm-save path not exercised.

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Open the Reconcile dialog, choose No, see bank-balance field, close with Escape

Fixture: [`reconcile_dialog/open_and_cancel.json`](reconcile_dialog/open_and_cancel.json) · operation `reconcile_dialog` · captured 2026-12-15

**Starting state**

AUD Checking: Starting Balance 1,000.00; AUD Rec 1 -10.00 cleared; AUD Rec 2 -20.00 uncleared; AUD Rec 3 +5.00 cleared. Header Cleared 995.00, Uncleared -20.00, Working 975.00. Account 'Not Yet Reconciled'.

**UI steps**

1. Click Reconcile (header)
2. Click No
3. Observe field 'Current balance at your bank' with disabled Next
4. Press Escape

**Observed result**

Dialog first asks whether the cleared balance matches (Yes/No). No shows a 'Current balance at your bank' input with Next disabled until a value is typed. Escape closes the dialog; nothing changed.

**After reload**

not checked

**Notes**

REC-01/REC-02 prompt flow. Opening and cancelling produced only background catalog syncs, no distinct write observed (not inspected beyond inv.py).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Reconcile with No, statement 990.00, cancel at the adjustment prompt

Fixture: [`reconcile_no/adjustment_prompt_cancel.json`](reconcile_no/adjustment_prompt_cancel.json) · operation `reconcile_no` · captured 2026-12-15

**Starting state**

AUD Checking: Starting Balance 1,000.00; AUD Rec 1 -10.00 cleared; AUD Rec 2 -20.00 uncleared; AUD Rec 3 +5.00 cleared. Header Cleared 995.00, Uncleared -20.00, Working 975.00. Account 'Not Yet Reconciled'.

**UI steps**

1. Reconcile
2. No
3. Fill bank balance 990
4. Next (shows Difference -5.00 and help text about comparing transactions)
5. Next (adjustment prompt with Cancel / Create Adjustment & Finish)
6. Cancel

**Observed result**

Difference of -5.00 shown (cleared 995.00 vs 990.00). Prompt offers Create Adjustment & Finish or Cancel. Cancel: no adjustment created, account stays Not Yet Reconciled, cleared 995.00.

**After reload**

not checked

**Notes**

REC-02. Two Next screens observed before the adjustment prompt; the first Next had a 'Don't Show Again' checkbox (not touched).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |

## Reconcile with No, statement 990.00, Create Adjustment & Finish

Fixture: [`reconcile_no/create_adjustment_and_finish.json`](reconcile_no/create_adjustment_and_finish.json) · operation `reconcile_no` · captured 2026-12-15

**Starting state**

AUD Checking: Starting Balance 1,000.00; AUD Rec 1 -10.00 cleared; AUD Rec 2 -20.00 uncleared; AUD Rec 3 +5.00 cleared. Header Cleared 995.00, Uncleared -20.00, Working 975.00. Account 'Not Yet Reconciled'.

**UI steps**

1. Reconcile
2. No
3. Fill 990
4. Next
5. Next
6. Create Adjustment & Finish
7. View All (to show hidden reconciled rows)

**Observed result**

Header became 'Reconciled a few seconds ago'. Cleared 990.00, Uncleared -20.00, Working 970.00. One new row dated 14/12/2026, payee 'Reconciliation Balance Adjustment', category 'Inflow: Ready to Assign', memo 'Entered automatically by YNAB', outflow 5.00. Reconciled rows are hidden by default; a 'Some transactions are hidden by filters / View All' link reveals them. Rec 2 (uncleared) stayed unlocked and visible.

**After reload**

not checked in this scenario

**Notes**

REC-02, REC-01 (default hiding). Rows shown reconciled via lock icon label 'This transaction is reconciled'.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_accounts, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Reconcile with Yes (cleared balance matches)

Fixture: [`reconcile_yes/reconcile_matching_balance.json`](reconcile_yes/reconcile_matching_balance.json) · operation `reconcile_yes` · captured 2026-12-15

**Starting state**

After Undo: cleared 995.00, uncleared -20.00, Not Yet Reconciled.

**UI steps**

1. Reconcile
2. Yes

**Observed result**

Account became 'Reconciled a few seconds ago' with no extra prompt; balances unchanged (995.00 / -20.00 / 975.00). Cleared rows locked; uncleared Rec 2 stayed unlocked.

**After reload**

header showed Reconciled after final reload

**Notes**

REC-01. No adjustment row created.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_accounts, be_transaction_groups; response: none |

## Toggle a row cleared then uncleared and read the header balances

Fixture: [`toggle_cleared/toggle_rec2_cleared.json`](toggle_cleared/toggle_rec2_cleared.json) · operation `toggle_cleared` · captured 2026-12-15

**Starting state**

AUD Checking: Starting Balance 1,000.00 cleared; AUD Rec 1 -10.00 cleared; AUD Rec 2 -20.00 uncleared; AUD Rec 3 +5.00 cleared. Header Cleared 995.00, Uncleared -20.00, Working 975.00.

**UI steps**

1. Click the cleared toggle on AUD Rec 2 (becomes cleared)
2. Read header
3. Click it again (back to uncleared)
4. Read header

**Observed result**

After first click header Cleared 975.00, Uncleared 0.00, Working 975.00. After second click Cleared 995.00, Uncleared -20.00, Working 975.00.

**After reload**

not checked

**Notes**

REC-01 (header arithmetic). Working balance unchanged by toggling.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations |

## Undo twice after the Adjustment reconcile

Fixture: [`undo/undo_after_reconcile.json`](undo/undo_after_reconcile.json) · operation `undo` · captured 2026-12-15

**Starting state**

Reconciled with adjustment; Rec 1 categorized to Groceries.

**UI steps**

1. Click Undo
2. Click Undo again

**Observed result**

First Undo reverted the Rec 1 category edit. Second Undo reverted the whole reconciliation in one step: account back to 'Not Yet Reconciled', adjustment row removed, cleared 995.00, working 975.00.

**After reload**

not checked

**Notes**

REC-05/REC-06 (full re-reconciliation Undo). Two window events in this slug.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_accounts, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations |
| 3 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_accounts, be_transaction_groups; response: none |

## Not captured or blocked

- **edit_reconciled / edit_reconciled_row_cancel** (uncaptured): Mislabelled window: slug says cancel but a category-only edit was saved without a warning. Ignore when building; observation kept in notes.
