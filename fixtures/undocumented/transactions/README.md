# Transactions

Source: `ynab_web_undocumented`. Redacted observations of the YNAB web app made with ordinary UI actions on a synthetic test plan. They describe what was observed; they are not an API contract and are not for replaying private calls.

## Add outflow dated in the future (20/12/2026), category left blank

Fixture: [`add/future_dated.json`](add/future_dated.json) · operation `add` · captured 2026-12-15

**Starting state**

Register: outflow 12.34 Groceries, inflow 50 RTA, Starting Balance; Working 1,037.66; app date 14/12/2026

**UI steps**

1. Add Transaction
2. date field set to 20/12/2026
3. payee AUD Store (existing)
4. outflow 5
5. memo AUD memo future
6. category not touched
7. Save

**Observed result**

Row saved under a 'Scheduled Transactions' group heading at the top of the register, dated 20/12/2026, 5.00 outflow. Category was auto-filled as 'Wants: Vacation' although I did not type one (the earlier AUD Store row used Groceries; origin of Vacation unverified). Working Balance stayed 1,037.66 and Uncleared stayed 37.66, i.e. the future row was NOT counted in the balance header.

**After reload**

not checked yet (final restore)

**Notes**

TX-01, TX-02. Date field uses DD/MM/YYYY. Future-dated row appears to be treated like an upcoming/scheduled item in the register (observation only).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups; response: be_monthly_subcategory_budget_calculations |

## Add inflow 50.00 to Ready to Assign

Fixture: [`add/inflow_rta.json`](add/inflow_rta.json) · operation `add` · captured 2026-12-15

**Starting state**

Checking working balance 987.66 (one outflow row 12.34 plus Starting Balance)

**UI steps**

1. Add Transaction
2. payee AUD Employer (new)
3. inflow 50
4. memo AUD memo inflow
5. category Ready to Assign from dropdown (typed 'Ready')
6. Save

**Observed result**

Row saved as 'Inflow: Ready to Assign'; Cleared 1,000.00 to 1,000.00 (Cleared line showed 37.66 uncleared total), Working 987.66 to 1,037.66

**After reload**

not checked yet (final restore)

**Notes**

TX-01. BEGIN mark was placed after payee/inflow/memo were typed (setup), before category pick and Save. RTA on plan page not read here.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Add outflow 12.34 AUD Store/Groceries with memo

Fixture: [`add/outflow_basic.json`](add/outflow_basic.json) · operation `add` · captured 2026-12-15

**Starting state**

AUD Checking register, working balance 1,000.00, only Starting Balance row

**UI steps**

1. Add Transaction
2. payee AUD Store (new)
3. category Groceries from dropdown
4. memo AUD memo
5. outflow 12.34
6. Save

**Observed result**

Row saved; Cleared 1,000.00, Uncleared -12.34, Working 987.66

**After reload**

not checked yet (checked at final restore)

**Notes**

TX-01. Plan Activity/Available not recorded for this scenario. New payee AUD Store created implicitly by typing it.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Save and add another

Fixture: [`add/save_and_add_another.json`](add/save_and_add_another.json) · operation `add` · captured 2026-12-15

**Starting state**

AUD Checking 1,000.00, no extra rows

**UI steps**

1. Add Transaction
2. payee AUD Store, category Vacation (from lists), memo AUD saa one, outflow 5.00
3. click Save and add another
4. in the fresh form: payee AUD Store, memo AUD saa two, outflow 6.00
5. Save

**Observed result**

First row saved (AUD Store, Vacation, 5.00) and a new blank add-form opened at once with the date kept at 15/12/2026 and payee/category/memo/amount empty. Second row then saved (category Vacation auto-filled from the payee, 6.00). Checking 1,000.00 -> 989.00.

**After reload**

not reloaded in this step

**Notes**

TX-ADD-ANOTHER-01. Rows dated today.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Enter an unparseable date (99/99/9999) in a new transaction

Fixture: [`add/validation_bad_date.json`](add/validation_bad_date.json) · operation `add` · captured 2026-12-15

**Starting state**

Working 1,030.00 (Register without blank row)

**UI steps**

1. Add Transaction
2. date field set to 99/99/9999
3. payee AUD Store
4. outflow 1
5. category left untouched
6. Save

**Observed result**

No validation error was shown. Row saved with date 14/12/2026 (the default date, so the invalid text was discarded or replaced), payee AUD Store, category auto-filled 'Wants: Vacation', outflow 1.00.

**After reload**

not checked

**Notes**

TX-02 (invalid date). Observed: invalid date is silently replaced by default date rather than rejected. 'No amount' validation is covered by add/validation_empty2 (blank row allowed). Category autofill gave Vacation again for AUD Store although the previous AUD Store row with a typed category used Groceries (source of Vacation unverified).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Save an Add Transaction editor with every field blank

Fixture: [`add/validation_empty2.json`](add/validation_empty2.json) · operation `add` · captured 2026-12-15

**Starting state**

Working 1,030.00; no blank rows

**UI steps**

1. Add Transaction
2. (no field touched)
3. Save

**Observed result**

A zero-amount row dated 14/12/2026 was persisted showing 'This needs a category'; Working Balance unchanged 1,030.00. No validation error was shown.

**After reload**

not checked

**Notes**

TX-EMPTY-01. Observed permissiveness. The first window 'validation_empty' is a no-op (helper path unset, nothing clicked): ignore.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_transactions |

## Delete a transaction, Undo, Redo

Fixture: [`delete/delete_and_undo.json`](delete/delete_and_undo.json) · operation `delete` · captured 2026-12-15

**Starting state**

Register includes a zero-amount 'This needs a category' row (the blank one); Working 1,030.00

**UI steps**

1. select blank row checkbox
2. toolbar More
3. Delete
4. Undo (toolbar)
5. Redo (toolbar)

**Observed result**

Delete removed the row immediately, no confirmation prompt. Undo restored the blank row. Redo removed it again. Balances unchanged (zero amount, so balance effect not shown by this row).

**After reload**

not checked

**Notes**

TX-EMPTY-01 (Undo removes the blank row per issue; here Undo of the delete restored it). Delete of a non-zero row not exercised separately (done in restore at the end).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations |
| 3 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations |

## Edit amount of an existing outflow

Fixture: [`edit/amount.json`](edit/amount.json) · operation `edit` · captured 2026-12-15

**Starting state**

AUD Checking register rows: 20/12 AUD Store 5.00 (future, Scheduled Transactions group), 14/12 AUD Employer inflow 50 RTA, 14/12 Starting Balance 1,000, and the edited row (AUD Store, Groceries, 'AUD memo', 12.34, uncleared). Working 1,037.66

**UI steps**

1. Click row's checkbox to select it
2. press Enter to open the inline editor
3. set outflow field to 20
4. click Save

**Observed result**

Outflow 12.34 to 20.00; Uncleared 37.66 to 30.00; Working 1,037.66 to 1,030.00.

**After reload**

not checked yet (final restore)

**Notes**

TX-01 (edit directions, one field at a time). Row selected via its checkbox and opened with Enter (no direct row click available in drive.py). 

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Cancel an edit with the Cancel button

Fixture: [`edit/cancel_button.json`](edit/cancel_button.json) · operation `edit` · captured 2026-12-15

**Starting state**

Same editor still open with memo 'AUD memo CANCELLED' and outflow 99 typed, unsaved

**UI steps**

1. click Cancel

**Observed result**

Editor closed; row unchanged: memo 'AUD memo edited', outflow 20.00; Working 1,030.00 (no balance change).

**After reload**

no reload needed (nothing saved)

**Notes**

TX-01 cancel without partial write. Whether the app sent any request is unverified; check inv for this window.

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Cancel an edit with the Escape key

Fixture: [`edit/cancel_escape2.json`](edit/cancel_escape2.json) · operation `edit` · captured 2026-12-15

**Starting state**

Edited row AUD Grocer / Dining out / 'AUD memo edited' / 20.00 outflow, cleared, red flag; Working 1,030.00

**UI steps**

1. select row via checkbox
2. Enter to open editor
3. memo field set to 'AUD memo CANCELLED'
4. outflow set to 99
5. press Escape (focus in the outflow input)

**Observed result**

Editor stayed OPEN after Escape (Cancel and Save buttons still present); the typed edits were not saved or discarded yet at that moment.

**After reload**

n/a

**Notes**

TX-01 cancel. Escape while focus is in an input did NOT close the editor in this window. The first attempt window 'cancel_escape' is a no-op (editor never opened because selection/Enter had lost focus): ignore it.

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Edit category of an existing outflow

Fixture: [`edit/category.json`](edit/category.json) · operation `edit` · captured 2026-12-15

**Starting state**

AUD Checking register rows: 20/12 AUD Store 5.00 (future, Scheduled Transactions group), 14/12 AUD Employer inflow 50 RTA, 14/12 Starting Balance 1,000, and the edited row (AUD Store, Groceries, 'AUD memo', 12.34, uncleared). Working 1,037.66

**UI steps**

1. Click row's checkbox to select it
2. press Enter to open the inline editor
3. typed 'Dining' in category field
4. picked 'Dining out' from dropdown
5. click Save

**Observed result**

Category Needs: Groceries to Wants: Dining out; balances unchanged (Working 1,037.66).

**After reload**

not checked yet (final restore)

**Notes**

TX-01 (edit directions, one field at a time). Row selected via its checkbox and opened with Enter (no direct row click available in drive.py). Plan Activity/Available not read.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_monthly_subcategory_budget_calculations |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: none |

## Edit cleared state of an existing outflow

Fixture: [`edit/cleared.json`](edit/cleared.json) · operation `edit` · captured 2026-12-15

**Starting state**

AUD Checking register rows: 20/12 AUD Store 5.00 (future, Scheduled Transactions group), 14/12 AUD Employer inflow 50 RTA, 14/12 Starting Balance 1,000, and the edited row (AUD Store, Groceries, 'AUD memo', 12.34, uncleared). Working 1,037.66

**UI steps**

1. Click row's checkbox to select it
2. press Enter to open the inline editor
3. clicked the toolbar 'Clear / Toggle cleared state' button for the selected row
4. click Save

**Observed result**

Row went from not cleared to cleared; Cleared Balance 1,000.00 to 980.00; Uncleared 30.00 to 50.00; Working unchanged 1,030.00.

**After reload**

not checked yet (final restore)

**Notes**

TX-01 (edit directions, one field at a time). Row selected via its checkbox and opened with Enter (no direct row click available in drive.py). 

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations |

## Edit date of an existing outflow

Fixture: [`edit/date.json`](edit/date.json) · operation `edit` · captured 2026-12-15

**Starting state**

AUD Checking register rows: 20/12 AUD Store 5.00 (future, Scheduled Transactions group), 14/12 AUD Employer inflow 50 RTA, 14/12 Starting Balance 1,000, and the edited row (AUD Store, Groceries, 'AUD memo', 12.34, uncleared). Working 1,037.66

**UI steps**

1. Click row's checkbox to select it
2. press Enter to open the inline editor
3. set date field to 13/12/2026
4. click Save

**Observed result**

Row date 14/12/2026 to 13/12/2026; row re-sorted to the bottom of the list below the other 14/12 rows. Balances unchanged (Working 1,037.66).

**After reload**

not checked yet (final restore)

**Notes**

TX-01 (edit directions, one field at a time). Row selected via its checkbox and opened with Enter (no direct row click available in drive.py). 

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: none |

## Edit flag colour of an existing outflow

Fixture: [`edit/flag.json`](edit/flag.json) · operation `edit` · captured 2026-12-15

**Starting state**

AUD Checking register rows: 20/12 AUD Store 5.00 (future, Scheduled Transactions group), 14/12 AUD Employer inflow 50 RTA, 14/12 Starting Balance 1,000, and the edited row (AUD Store, Groceries, 'AUD memo', 12.34, uncleared). Working 1,037.66

**UI steps**

1. Click row's checkbox to select it
2. press Enter to open the inline editor
3. clicked toolbar 'Flag' button
4. clicked 'Red'
5. click Save

**Observed result**

Red flag applied to the selected row (flag icon not read as text; toolbar changed). Balances unchanged.

**After reload**

not checked yet (final restore)

**Notes**

TX-01 (edit directions, one field at a time). Row selected via its checkbox and opened with Enter (no direct row click available in drive.py). Flag applied directly from toolbar, no Save step. Flag state not verified beyond toolbar closing.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: none |

## Edit memo of an existing outflow

Fixture: [`edit/memo.json`](edit/memo.json) · operation `edit` · captured 2026-12-15

**Starting state**

AUD Checking register rows: 20/12 AUD Store 5.00 (future, Scheduled Transactions group), 14/12 AUD Employer inflow 50 RTA, 14/12 Starting Balance 1,000, and the edited row (AUD Store, Groceries, 'AUD memo', 12.34, uncleared). Working 1,037.66

**UI steps**

1. Click row's checkbox to select it
2. press Enter to open the inline editor
3. set memo field to 'AUD memo edited'
4. click Save

**Observed result**

Memo 'AUD memo' to 'AUD memo edited'; balances unchanged.

**After reload**

not checked yet (final restore)

**Notes**

TX-01 (edit directions, one field at a time). Row selected via its checkbox and opened with Enter (no direct row click available in drive.py). 

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: none |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |

## Edit payee of an existing outflow

Fixture: [`edit/payee.json`](edit/payee.json) · operation `edit` · captured 2026-12-15

**Starting state**

AUD Checking register rows: 20/12 AUD Store 5.00 (future, Scheduled Transactions group), 14/12 AUD Employer inflow 50 RTA, 14/12 Starting Balance 1,000, and the edited row (AUD Store, Groceries, 'AUD memo', 12.34, uncleared). Working 1,037.66

**UI steps**

1. Click row's checkbox to select it
2. press Enter to open the inline editor
3. set payee field to AUD Grocer
4. click Save

**Observed result**

Payee AUD Store to AUD Grocer (new payee typed); category stayed Groceries; balances unchanged.

**After reload**

not checked yet (final restore)

**Notes**

TX-01 (edit directions, one field at a time). Row selected via its checkbox and opened with Enter (no direct row click available in drive.py). Changing the payee did not alter the category.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: none |

## Selecting an existing payee auto-fills its last category

Fixture: [`payee/autofill_existing_payee.json`](payee/autofill_existing_payee.json) · operation `payee` · captured 2026-12-15

**Starting state**

AUD Visa register; payee AUD Grocer last used with Groceries on this card

**UI steps**

1. Add Transaction in AUD Visa
2. typed 'AUD Grocer' in payee
3. picked existing payee from dropdown
4. read category field
5. Cancel

**Observed result**

Category field auto-filled with 'Needs: Groceries' (the category last used with AUD Grocer). Nothing saved.

**After reload**

n/a

**Notes**

TX-01 payee autofill. Earlier observation: AUD Store was auto-filled with 'Wants: Vacation' on a new row although its earlier row used Groceries then Dining out is unverified (no clear last-category rule: the Vacation fill happened for AUD Store both times). Typing a new payee name (e.g. AUD Store, AUD Employer) created the payee on Save with no extra prompt.

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Split total mismatch: Adjust Manually

Fixture: [`split/adjust_manually.json`](split/adjust_manually.json) · operation `split` · captured 2026-12-15

**Starting state**

AUD Checking 959.00

**UI steps**

1. Add Transaction
2. payee AUD Store, memo AUD split manual, outflow 30.00
3. category Split (Multiple Categories)
4. line 1 Groceries 20.00, line 2 Vacation 5.00
5. Save -> prompt
6. Adjust Manually
7. changed line 2 Vacation outflow to 10.00
8. Save

**Observed result**

Adjust Manually closed the prompt and kept the editor open with 'Amount remaining to assign: 5.00' shown; no row was saved until I edited line 2 to 10.00 and pressed Save (lines 20.00 + 10.00 = 30.00). Checking 959.00 -> 929.00.

**After reload**

not reloaded in this step

**Notes**

TX-SPLIT-03. Window covers the first Save (prompt) through the final Save.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_subtransactions, be_transactions |

## Split total mismatch: Auto-Distribute

Fixture: [`split/auto_distribute.json`](split/auto_distribute.json) · operation `split` · captured 2026-12-15

**Starting state**

AUD Checking 989.00

**UI steps**

1. Add Transaction
2. payee AUD Store, memo AUD split auto, outflow 30.00
3. category: Split (Multiple Categories)
4. line 1 Groceries 20.00, line 2 Vacation 5.00 (sum 25.00)
5. Save (prompt appeared: 'The total is -30.00, but the splits add up to -25.00. How would you like to handle the unassigned -5.00?' with Auto-Distribute / Update Total / Adjust Manually)
6. Auto-Distribute
7. Save

**Observed result**

Auto-Distribute scaled the lines proportionally in the open editor: Groceries 20.00 -> 24.00 and Vacation 5.00 -> 6.00 (total stays 30.00); the editor stayed open until the second Save, which posted the split. Checking 989.00 -> 959.00.

**After reload**

not reloaded in this step

**Notes**

TX-SPLIT-01. The recorded window covers the second Save only (the first Save only raised the prompt; the Auto-Distribute click rewrote the lines locally, unverified whether it made a request).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_subtransactions, be_transactions |

## Convert a split back to a single category

Fixture: [`split/convert_to_single.json`](split/convert_to_single.json) · operation `split` · captured 2026-12-15

**Starting state**

Split parent 20.00: Groceries 10, Dining out 10, blank Vacation line; Working 1,010.00

**UI steps**

1. open editor
2. parent category field typed 'Groceries'
3. picked Groceries from the dropdown
4. Save

**Observed result**

The split children were removed and the row saved as a single 20.00 outflow with 'This needs a category' (uncategorized). The Groceries choice made in the parent category field was NOT applied. Working Balance unchanged 1,010.00.

**After reload**

not checked yet

**Notes**

TX-SPLIT-01/02. Observed: dropping the split leaves the transaction uncategorized rather than taking the category typed in the same edit. Unverified whether the pick did not register or was discarded by the conversion.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations |

## Split with an outflow line and an inflow line

Fixture: [`split/mixed_signs.json`](split/mixed_signs.json) · operation `split` · captured 2026-12-15

**Starting state**

AUD Checking 929.00

**UI steps**

1. Add Transaction
2. payee AUD Store, memo AUD split mixed, outflow 10.00
3. category Split (Multiple Categories)
4. line 1 Groceries outflow 20.00
5. line 2 Vacation inflow 10.00 (outflow emptied)
6. Save

**Observed result**

No mismatch prompt: lines 20.00 outflow and 10.00 inflow net to the 10.00 outflow total. Row saved with the Groceries line shown as outflow 20.00 and the Vacation line as inflow 10.00. Checking 929.00 -> 919.00.

**After reload**

not reloaded in this step

**Notes**

TX-SPLIT-04.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_subtransactions, be_transactions |

## Remove a split line by blanking its amount

Fixture: [`split/remove_line2.json`](split/remove_line2.json) · operation `split` · captured 2026-12-15

**Starting state**

Split parent 25.00: Groceries 10, Dining out 10, Vacation 5; Working 1,005.00

**UI steps**

1. open editor (checkbox then Enter)
2. click the line's RemoveSubTransaction icon button twice (no visible effect on the Vacation line)
3. clear the Vacation line amount
4. Save
5. mismatch prompt shown: total -25.00, splits add up to -20.00, unassigned -5.00
6. Update Total
7. Save

**Observed result**

The icon-only remove button (data-register-area=RemoveSubTransaction) did not remove the line when clicked via a synthetic mouse click (unverified whether a hover state is needed). Clearing the amount and choosing Update Total saved parent 20.00 with Groceries 10, Dining out 10 and a Vacation line that is still listed with a blank amount. Uncleared 25.00 to 30.00 (the 50.00 inflow minus the split parent); Working 1,005.00 to 1,010.00.

**After reload**

not checked yet

**Notes**

TX-SPLIT-02 (a blank child leaves a mismatch; Update Total adjusts the parent), TX-SPLIT-01. Working Balance rose by 5 because the parent shrank from 25 to 20. A split line with a blank amount is kept after saving (observed).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_subtransactions, be_transactions |

## Update Total after a split mismatch, then Save

Fixture: [`split/save_after_update_total.json`](split/save_after_update_total.json) · operation `split` · captured 2026-12-15

**Starting state**

Editor open with parent 30.00, lines 10/10/5, mismatch prompt shown

**UI steps**

1. click Update Total
2. click Save

**Observed result**

Update Total changed the parent to 25.00 and 'Amount remaining to assign' to 0.00 with the editor still open; Save then persisted parent 25.00 with lines Groceries 10, Dining out 10, Vacation 5. Uncleared 20.00 to 25.00; Working 1,000.00 to 1,005.00 (cash outflow reduced from 30 to 25).

**After reload**

not checked yet (final restore)

**Notes**

TX-SPLIT-01 second Save persisted. The click on Update Total is in the window of unbalanced_validation (END after it); the Save is in this window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_subtransactions, be_transactions |

## Create a 3-way split outflow of 30.00

Fixture: [`split/three_way_create.json`](split/three_way_create.json) · operation `split` · captured 2026-12-15

**Starting state**

Working 1,030.00; no split rows; Dining out Available showed -20.00 in the dropdown (from my earlier edit)

**UI steps**

1. Add Transaction
2. payee AUD Split Store
3. outflow 30
4. category field typed 'Split' then picked 'Split (Multiple Categories)'
5. split line 1: Groceries 10
6. line 2: Dining out 15
7. Add another split
8. line 3: Vacation 5
9. Save

**Observed result**

Split parent saved 'Split (Multiple Categories)...' 30.00 with child rows Groceries 10.00, Dining out 15.00, Vacation 5.00. Working Balance 1,030.00 to 1,000.00 (reduced once by 30, not by 60).

**After reload**

not checked

**Notes**

TX-SPLIT-01 (balanced split, cash reduced once). Third line used a category, not RTA (an outflow cannot go to RTA). Plan Activity not read.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_subtransactions, be_transactions |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |

## Edit one split line so the lines no longer add up to the parent

Fixture: [`split/unbalanced_validation.json`](split/unbalanced_validation.json) · operation `split` · captured 2026-12-15

**Starting state**

Split parent 30.00 with Groceries 10, Dining out 15, Vacation 5; Working 1,000.00

**UI steps**

1. select split parent via checkbox
2. Enter to edit
3. Dining out line 15 to 10
4. Save

**Observed result**

Instead of saving, an inline message appeared: 'The total is -30.00, but the splits add up to -25.00. How would you like to handle the unassigned -5.00?' with buttons Auto-Distribute, Update Total, Adjust Manually. A line 'Amount remaining to assign: 5.00' showed in the editor. Nothing saved yet.

**After reload**

n/a

**Notes**

TX-SPLIT-01 mismatch (total30/children25/remainder5). Auto-Distribute and Adjust Manually not exercised.

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Not captured or blocked

- **edit / cancel_escape** (uncaptured): No-op window: the editor never opened.
- **split / auto_distribute_adjust_manually** (uncaptured): Superseded: captured as transactions/split/auto_distribute and transactions/split/adjust_manually.
- **split / remove_line** (uncaptured): No-op window: the removal was not saved.
