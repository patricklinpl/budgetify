# Register

Source: `ynab_web_undocumented`. Redacted observations of the YNAB web app made with ordinary UI actions on a synthetic test plan. They describe what was observed; they are not an API contract and are not for replaying private calls.

## Open Categorize on two selected rows then Escape

Fixture: [`bulk/categorize_cancel.json`](bulk/categorize_cancel.json) · operation `bulk` · captured 2026-12-15

**Starting state**

two rows selected.

**UI steps**

1. Click Categorize
2. Escape

**Observed result**

Menu shows category groups (Inflow, Bills, Needs, Wants) as menu items. Escape closed it; no change.

**After reload**

not checked

**Notes**

Only the first-level menu was read; sub-category selection not exercised.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |

## Toggle cleared on two selected rows via bar

Fixture: [`bulk/clear_two_selected.json`](bulk/clear_two_selected.json) · operation `bulk` · captured 2026-12-15

**Starting state**

memo 6 and memo 5 rows selected, uncleared, red-flagged.

**UI steps**

1. Click Clear (Toggle cleared state C)

**Observed result**

Cleared 1,000.00 -> 890.00; Uncleared -210 -> -100; working 790 unchanged.

**After reload**

not checked

**Notes**

Bar then offered 'Mark as Uncleared' under More.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations |

## Export the two selected transactions to CSV

Fixture: [`export/export_selected_confirm.json`](export/export_selected_confirm.json) · operation `export` · captured 2026-12-15

**Starting state**

memo 6 and memo 5 selected.

**UI steps**

1. More
2. Export 2 Transactions
3. Export

**Observed result**

One CSV 'Selected Transactions for Budgetify audit (synthetic) as of 2026-12-14 23-15.csv' with 2 data rows. Header: Account, Flag, Date, Payee, Category Group/Category, Category Group, Category, Memo, Outflow, Inflow, Cleared. Rows: AUD Checking, Red, 14/12/2026, AUD Cafe / AUD Grocer, ..., Outflow $60.00 / $50.00, Inflow $0.00, Cleared.

**After reload**

n/a

**Notes**

drive.py downloads did not redirect: Chrome saved to ~/Downloads; I moved the file to raw/downloads. Amounts are formatted $x.xx, dates dd/mm/yyyy. Register-wide and plan-wide export not exercised (no separate control found).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## CSV with rows dated before the account Starting Balance: skipped, Include Earlier option, Cancel

Fixture: [`file_import/csv_earlier_rows.json`](file_import/csv_earlier_rows.json) · operation `file_import` · captured 2026-12-15

**Starting state**

AUD Checking 983.26, Starting Balance dated 14/12/2026.

**UI steps**

1. File Import
2. drive.py upload aud_import.csv (dates 10-12/12/2026)
3. dialog asked date format unclear (first row reads 10/12/2026); select December 10, 2026 (DD/MM/YYYY), Save
4. read dialog
5. tick Include 3 transactions dated before account start date or last reconciliation
6. read preview and Import state
7. Cancel

**Observed result**

Before ticking: 0 Transactions will be imported, No Transactions to import, 3 transactions will be skipped, with the text: This file has transactions dated before the account start date or last reconciliation. Importing them will modify the start date for this account. Import button disabled. After ticking Include: 3 Transactions will be imported, preview rows 10/12, 11/12, 12/12/2026 (-12.50, -4.25, +7.00), 0 transactions will be skipped, Import enabled. Cancel closed it; nothing imported, Cleared -16.74 / Working 983.26 unchanged.

**After reload**

n/a, nothing imported

**Notes**

Requirement IMPORT-01. The date-format question with Save appeared only for this ambiguous-dated file. Include Earlier was NOT imported (it would move the account start date).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/file_based_import/parsings` | 200 | - |
| 2 | `GET /api/file_based_import/accounts/{id}/setting` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |

## CSV file import with column mapping (aud_g1.csv)

Fixture: [`file_import/csv_import.json`](file_import/csv_import.json) · operation `file_import` · captured 2026-12-15

**Starting state**

AUD Checking 1,000.00 (only the Starting Balance row, 14/12/2026). RTA 1,000.00.

**UI steps**

1. AUD Checking
2. File Import
3. drive.py upload aud_g1.csv
4. dialog: Destination account preselected AUD Checking; Date/Payee/Memo already auto-mapped to date/payee/memo; no date-format question appeared (14/12/2026 is unambiguous)
5. select Outflow=amount: preview showed signs inverted (-12.50 row shown +$12.50), so reset Outflow to Select... and select Inflow=amount: preview showed -$12.50, -$4.25, +$7.00
6. click Import
7. click OK on Import Successful

**Observed result**

Preview listed 3 rows with date/payee/memo/amount. After Import: dialog Import Successful: 3 transactions have been successfully imported. Rows added: 14/12 Aud Import Store 12.50 outflow, 15/12 Aud Import Cafe 4.25 outflow, 15/12 Aud Import Refund 7.00 inflow. All 3 cleared (This transaction is cleared) and showing the needs-approval icon (unapproved). Outflows category = This needs a category (uncategorized); Refund category = Inflow: Ready to Assign. Payee displayed title-cased (Aud Import Store) vs CSV AUD Import Store. Balances: Cleared -9.75, Uncleared 1,000.00 (Starting Balance), Working 990.25; sidebar AUD Checking 990.25.

**After reload**

not reloaded in this scenario; reload checked at the end of batch

**Notes**

Requirements IMPORT-01. Date format select was not offered. Mapping both Outflow and Inflow to the same amount column was not tried. Residue: 3 imported rows and payees, removed at end of batch.

**Public v1 API (#330, separate corpus)**

POST /transactions/import is a different (linked-account) feature; not equivalent.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/file_based_import/parsings` | 200 | - |
| 2 | `GET /api/file_based_import/accounts/{id}/setting` | 404 | - |
| 3 | `POST /api/file_based_import/accounts/{id}/enrichments` | 200 | - |
| 4 | `PUT /api/file_based_import/accounts/{id}/setting` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Re-import the same CSV file: rows are matched, not added

Fixture: [`file_import/csv_reimport_duplicates.json`](file_import/csv_reimport_duplicates.json) · operation `file_import` · captured 2026-12-15

**Starting state**

AUD Checking 990.25 with the 3 imported rows (AUD Import Store/Cafe/Refund).

**UI steps**

1. File Import
2. drive.py upload aud_g1.csv (saved mapping applied)
3. Import
4. OK

**Observed result**

Dialog titled Import Matched: 3 transactions have been successfully imported. All transactions were matched to already entered or imported transactions, so there is nothing else to do. Register still showed exactly 3 imported rows plus Starting Balance (no duplicates added). Cleared -9.75, Working 990.25 unchanged.

**After reload**

not reloaded here

**Notes**

Requirement IMPORT-01. Outcome: 3 matched, 0 added, 0 skipped. Dialog wording says imported though they were matched.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/file_based_import/parsings` | 200 | - |
| 2 | `GET /api/file_based_import/accounts/{id}/setting` | 200 | - |
| 3 | `POST /api/file_based_import/accounts/{id}/enrichments` | 200 | - |
| 4 | `PUT /api/file_based_import/accounts/{id}/setting` | 200 | - |

## CSV import: Swap Inflow/Outflow changes the preview, then Cancel

Fixture: [`file_import/csv_swap_preview_cancel.json`](file_import/csv_swap_preview_cancel.json) · operation `file_import` · captured 2026-12-15

**Starting state**

AUD Checking 990.25 after the csv_import step (3 imported rows). Mapping was remembered from the earlier import (date/payee/memo auto-mapped, Inflow=amount).

**UI steps**

1. File Import
2. drive.py upload aud_g1.csv
3. preview read: -12.50, -4.25, +7.00
4. tick Swap Inflow and Outflow
5. read preview
6. Cancel

**Observed result**

Before swap preview amounts -$12.50, -$4.25, +$7.00; after swap +$12.50, +$4.25, -$7.00 (signs flipped). Cancel closed the dialog; Cleared -9.75, Working 990.25 unchanged, nothing imported. The preview did not flag rows already in the register.

**After reload**

n/a, nothing changed

**Notes**

Requirement IMPORT-02. Cancel produced no import request; the upload itself parsed server side (see inv: parsings).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/file_based_import/parsings` | 200 | - |
| 2 | `GET /api/file_based_import/accounts/{id}/setting` | 200 | - |

## Open File Import dialog

Fixture: [`file_import/open_dialog_cancel.json`](file_import/open_dialog_cancel.json) · operation `file_import` · captured 2026-12-15

**Starting state**

AUD Checking with 6 rows 14/12/2026, all uncleared: memo1 Grocer/Groceries 10; memo2 Grocer/Dining out 20; memo3 Cafe/Groceries 30; memo4 Cafe/Dining out 40; memo5 Grocer/Groceries 50; memo6 Cafe/Dining out 60; plus Starting Balance 1,000 reconciled-cleared. Header cleared 1,000, uncleared -210.

**UI steps**

1. Click File Import
2. Read dialog
3. Close

**Observed result**

Dialog 'File Import': download a file from your bank; recommended OFX, QFX, CSV; supported QIF; 'Transactions entered by you will match automatically. Direct Import duplicates are skipped.'; Choose File button and a Learn More link.

**After reload**

n/a

**Notes**

Window may have an unclosed dialog afterwards; no import occurred.

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## QFX import that adds 2 rows (aud_g1.qfx)

Fixture: [`file_import/qfx_import.json`](file_import/qfx_import.json) · operation `file_import` · captured 2026-12-15

**Starting state**

AUD Checking 990.25 with 3 CSV-imported rows.

**UI steps**

1. File Import
2. drive.py upload aud_g1.qfx
3. dialog: 2 transactions will be imported from CHECKING: **0001 into [Select an account...]; selected Destination account AUD Checking
4. preview 14/12 AUD QFX Store 9.99 outflow, 15/12 AUD QFX Refund 3.00 inflow; options Import Memos, Swap Payee and Memo, Swap Inflow and Outflow, Remember setting
5. Import
6. OK

**Observed result**

Import Successful: 2 transactions have been successfully imported. Added 14/12 Aud Qfx Store 9.99 outflow (This needs a category), 15/12 Aud Qfx Refund 3.00 inflow (Inflow: Ready to Assign), memos AUD qfx 11/12. Balances after: Cleared -16.74, Uncleared 1,000.00, Working 983.26 (sidebar AUD Checking 983.26).

**After reload**

not reloaded here

**Notes**

Requirement IMPORT-QFX-01. Destination account was NOT preselected for QFX (had to be chosen) unlike CSV. Payees shown title-cased.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/file_based_import/parsings` | 200 | - |
| 2 | `GET /api/file_based_import/accounts/{id}/setting` | 200 | - |
| 3 | `POST /api/file_based_import/accounts/{id}/enrichments` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |
| 5 | `PUT /api/file_based_import/accounts/{id}/setting` | 200 | - |

## Re-import the same QFX file: rows are matched, not added

Fixture: [`file_import/qfx_reimport_duplicates.json`](file_import/qfx_reimport_duplicates.json) · operation `file_import` · captured 2026-12-15

**Starting state**

AUD Checking 983.26 with 2 QFX-imported rows.

**UI steps**

1. File Import
2. drive.py upload aud_g1.qfx (destination AUD Checking was preselected this time; re-selected it)
3. Import
4. OK

**Observed result**

Dialog Import Matched: 2 transactions ... All transactions were matched to already entered or imported transactions. Cleared -16.74 and Working 983.26 unchanged; no new rows.

**After reload**

not reloaded here

**Notes**

Requirement IMPORT-QFX-01. 2 matched, 0 added. The FITID values are unchanged in the file; whether matching uses FITID or date/amount is unverified.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/file_based_import/parsings` | 200 | - |
| 2 | `GET /api/file_based_import/accounts/{id}/setting` | 200 | - |
| 3 | `POST /api/file_based_import/accounts/{id}/enrichments` | 200 | - |
| 4 | `PUT /api/file_based_import/accounts/{id}/setting` | 200 | - |

## Approve several imported rows at once (bulk Approve)

Fixture: [`import_review/approve_all.json`](import_review/approve_all.json) · operation `import_review` · captured 2026-12-15

**Starting state**

AUD Checking Working 993.25; 3 rows still needing approval (Aud Qfx Refund 3.00, Aud Import Refund 7.00, Aud Import Store 12.50); Cafe already approved.

**UI steps**

1. tick the 3 unapproved rows individually (Check all not used, to avoid ticking Starting Balance); drive.py selected listed exactly these 3
2. click Approve in the bottom bar

**Observed result**

All needs-approval icons were gone (count 0) after the single bulk Approve; amounts and categories unchanged (outflow still This needs a category). Rows stayed ticked.

**After reload**

checked at end of batch

**Notes**

Requirement MATCH-01. No separate approve-all control was seen; bulk Approve on the ticked rows is the equivalent. Check all was deliberately not used.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations |

## Approve one imported row

Fixture: [`import_review/approve_one.json`](import_review/approve_one.json) · operation `import_review` · captured 2026-12-15

**Starting state**

AUD Checking 983.26 with 5 imported rows, all cleared and showing the needs-approval info icon (the icon is a tooltip, clicking it did nothing and produced no request).

**UI steps**

1. tick the checkbox of the AUD import 2 / Aud Import Cafe row (drive.py selected confirmed only that row)
2. click Approve in the bottom action bar (buttons: Approve A, Reject shift R, Categorize K, More)

**Observed result**

Needs-approval icons went from 5 to 4; the Cafe row lost its icon. Row stayed cleared, category still This needs a category, amounts unchanged. Row stayed ticked.

**After reload**

checked at end of batch via reload

**Notes**

Requirement MATCH-01 (import review). checkrow refused (2 matches per row text), so the row checkbox was clicked by index and verified with drive.py selected. The bottom bar appears only when a row is ticked.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations |

## Manual transaction, then import a file row that matches it

Fixture: [`import_review/manual_then_import_match.json`](import_review/manual_then_import_match.json) · operation `import_review` · captured 2026-12-15

**Starting state**

AUD Checking Working 993.25: Cafe 4.25, Qfx Refund 3.00, Import Refund 7.00, Import Store 12.50 and Starting Balance, all imported rows approved and cleared.

**UI steps**

1. Add Transaction
2. payee AUD Match Store, category Groceries (chosen from the dropdown list with Enter), memo AUD match manual, outflow 3.21, date left at 15/12/2026, Save
3. File Import
4. drive.py upload aud_g1_match.csv (date 15/12/2026, AUD Match Store, AUD match 1, -3.21; Inflow=amount mapping was remembered)
5. Import
6. OK

**Observed result**

Manual row saved as uncleared (Needs: Groceries). After import the dialog was titled Import Matched: 1 transaction ... All transactions were matched to already entered or imported transactions. No second row was added: one row AUD Match Store 3.21, still category Needs: Groceries, memo still AUD match manual (not replaced by AUD match 1), payee kept the manually typed casing AUD Match Store. The row became cleared (This transaction is cleared). Cleared balance -6.75 -> -9.96, Uncleared 1,000.00, Working 993.25 -> 990.04.

**After reload**

checked at end of batch

**Notes**

Requirement MATCH-01. Whether a match link is stored is unverified; unmatch is a separate scenario.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/file_based_import/parsings` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |
| 3 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |
| 4 | `GET /api/file_based_import/accounts/{id}/setting` | 200 | - |
| 5 | `POST /api/file_based_import/accounts/{id}/enrichments` | 200 | - |
| 6 | `PUT /api/file_based_import/accounts/{id}/setting` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations |

## Match two rows again (manual + imported)

Fixture: [`import_review/match_again.json`](import_review/match_again.json) · operation `import_review` · captured 2026-12-15

**Starting state**

Two rows AUD Match Store 3.21 after unmatch (manual uncleared, imported cleared and needs approval). Working 986.83.

**UI steps**

1. tick both rows (clicked each row checkbox by index; drive.py selected listed exactly the two AUD Match Store rows: memos AUD match manual and AUD match 1)
2. click Match (M) in the bottom bar

**Observed result**

The two rows merged back into one AUD Match Store 3.21 row (Needs: Groceries, memo AUD match manual, cleared). Cleared -9.96, Uncleared 1,000.00, Working 990.04, identical to the first match state. A tip toast: Keyboard Tip: Press M to match two selected transactions.

**After reload**

checked at end of batch

**Notes**

Requirement MATCH-01. The matched row kept the manual memo, and the imported memo was dropped. It stays selected with Unmatch available.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations |

## Reject one imported row

Fixture: [`import_review/reject_one.json`](import_review/reject_one.json) · operation `import_review` · captured 2026-12-15

**Starting state**

AUD Checking 983.26; 5 imported rows; Cafe approved.

**UI steps**

1. tick only the 14/12 Aud Qfx Store 9.99 row (confirmed with drive.py selected)
2. click Reject in the bottom bar

**Observed result**

The row disappeared from the register immediately with no confirmation dialog (Aud Qfx Store 9.99 gone; 4 imported rows plus Starting Balance remain). A tip toast appeared: Keyboard Tip: Press A to approve selected transactions. Balances afterwards: Cleared -6.75, Uncleared 1,000.00, Working 993.25 (the 9.99 outflow removed).

**After reload**

checked at end of batch

**Notes**

Requirement MATCH-01. The rejected row was removed from the register (deleted rather than hidden is unverified from the UI alone). Re-importing aud_g1.qfx would show whether the FITID is remembered; not tried.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations |

## Unmatch a matched import row

Fixture: [`import_review/unmatch.json`](import_review/unmatch.json) · operation `import_review` · captured 2026-12-15

**Starting state**

One matched row AUD Match Store 3.21 (manual memo AUD match manual, cleared). Cleared -9.96, Working 990.04.

**UI steps**

1. tick the matched row only (drive.py selected confirmed)
2. click Unmatch (shift U) in the bottom bar (also listed in the More menu next to Match M and Duplicate)

**Observed result**

The one row became two rows, both AUD Match Store 3.21: the manual row (memo AUD match manual, Needs: Groceries, not cleared, approved) and the imported row (memo AUD match 1, category Needs: Groceries, cleared, needs approval). Balances after: Cleared -9.96 (unchanged: the 3.21 imported row is cleared, the manual row is uncleared), Uncleared 996.79 (1,000.00 - 3.21), Working 986.83 (was 990.04, now counts both rows).

**After reload**

checked at end of batch

**Notes**

Requirement MATCH-01. The imported row received the category Groceries on unmatch, though the CSV carried none (it matches the manual row or the payee default; unverified which). Working balance fell by 3.21 because the duplicate now counts twice.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Register text search '40'

Fixture: [`search/by_amount.json`](search/by_amount.json) · operation `search` · captured 2026-12-15

**Starting state**

AUD Checking with 6 rows 14/12/2026, all uncleared: memo1 Grocer/Groceries 10; memo2 Grocer/Dining out 20; memo3 Cafe/Groceries 30; memo4 Cafe/Dining out 40; memo5 Grocer/Groceries 50; memo6 Cafe/Dining out 60; plus Starting Balance 1,000 reconciled-cleared. Header cleared 1,000, uncleared -210.

**UI steps**

1. Type '40' in 'Find the transactions you're looking for...'
2. Press Enter
3. Clear the box and Enter

**Observed result**

Showed only the 40.00 row (memo 4).

**After reload**

not applicable

**Notes**

Requirement IDs: none found for #62 register search in the checked issue lines (unverified).  Search is a UI filter; no distinct first-party request was inspected beyond background catalog syncs (unverified).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Register text search 'Dining'

Fixture: [`search/by_category.json`](search/by_category.json) · operation `search` · captured 2026-12-15

**Starting state**

AUD Checking with 6 rows 14/12/2026, all uncleared: memo1 Grocer/Groceries 10; memo2 Grocer/Dining out 20; memo3 Cafe/Groceries 30; memo4 Cafe/Dining out 40; memo5 Grocer/Groceries 50; memo6 Cafe/Dining out 60; plus Starting Balance 1,000 reconciled-cleared. Header cleared 1,000, uncleared -210.

**UI steps**

1. Type 'Dining' in 'Find the transactions you're looking for...'
2. Press Enter
3. Clear the box and Enter

**Observed result**

Showed memos 6,4,2 (Dining out rows): search also matches category.

**After reload**

not applicable

**Notes**

Requirement IDs: none found for #62 register search in the checked issue lines (unverified).  Search is a UI filter; no distinct first-party request was inspected beyond background catalog syncs (unverified).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Register text search 'memo 3'

Fixture: [`search/by_memo.json`](search/by_memo.json) · operation `search` · captured 2026-12-15

**Starting state**

AUD Checking with 6 rows 14/12/2026, all uncleared: memo1 Grocer/Groceries 10; memo2 Grocer/Dining out 20; memo3 Cafe/Groceries 30; memo4 Cafe/Dining out 40; memo5 Grocer/Groceries 50; memo6 Cafe/Dining out 60; plus Starting Balance 1,000 reconciled-cleared. Header cleared 1,000, uncleared -210.

**UI steps**

1. Type 'memo 3' in 'Find the transactions you're looking for...'
2. Press Enter
3. Clear the box and Enter

**Observed result**

Showed only memo 3 row.

**After reload**

not applicable

**Notes**

Requirement IDs: none found for #62 register search in the checked issue lines (unverified).  Search is a UI filter; no distinct first-party request was inspected beyond background catalog syncs (unverified).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Register text search 'AUD Cafe'

Fixture: [`search/by_payee.json`](search/by_payee.json) · operation `search` · captured 2026-12-15

**Starting state**

AUD Checking with 6 rows 14/12/2026, all uncleared: memo1 Grocer/Groceries 10; memo2 Grocer/Dining out 20; memo3 Cafe/Groceries 30; memo4 Cafe/Dining out 40; memo5 Grocer/Groceries 50; memo6 Cafe/Dining out 60; plus Starting Balance 1,000 reconciled-cleared. Header cleared 1,000, uncleared -210.

**UI steps**

1. Type 'AUD Cafe' in 'Find the transactions you're looking for...'
2. Press Enter
3. Clear the box and Enter

**Observed result**

Showed memos 6,4,3 (the three Cafe rows).

**After reload**

not applicable

**Notes**

Requirement IDs: none found for #62 register search in the checked issue lines (unverified).  Search is a UI filter; no distinct first-party request was inspected beyond background catalog syncs (unverified).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Register text search 'zzz'

Fixture: [`search/no_match.json`](search/no_match.json) · operation `search` · captured 2026-12-15

**Starting state**

AUD Checking with 6 rows 14/12/2026, all uncleared: memo1 Grocer/Groceries 10; memo2 Grocer/Dining out 20; memo3 Cafe/Groceries 30; memo4 Cafe/Dining out 40; memo5 Grocer/Groceries 50; memo6 Cafe/Dining out 60; plus Starting Balance 1,000 reconciled-cleared. Header cleared 1,000, uncleared -210.

**UI steps**

1. Type 'zzz' in 'Find the transactions you're looking for...'
2. Press Enter
3. Clear the box and Enter

**Observed result**

No rows shown.

**After reload**

not applicable

**Notes**

Requirement IDs: none found for #62 register search in the checked issue lines (unverified).  Search is a UI filter; no distinct first-party request was inspected beyond background catalog syncs (unverified).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Select two rows and apply Flag Red from the selection bar

Fixture: [`selection/select_two_rows_bar.json`](selection/select_two_rows_bar.json) · operation `selection` · captured 2026-12-15

**Starting state**

AUD Checking with 6 rows 14/12/2026, all uncleared: memo1 Grocer/Groceries 10; memo2 Grocer/Dining out 20; memo3 Cafe/Groceries 30; memo4 Cafe/Dining out 40; memo5 Grocer/Groceries 50; memo6 Cafe/Dining out 60; plus Starting Balance 1,000 reconciled-cleared. Header cleared 1,000, uncleared -210.

**UI steps**

1. Tick checkbox on memo 6 row and memo 5 row
2. Footer shows 'Selected Total (2)' -110.00 with Categorize, Flag, Clear(toggle cleared), More
3. Flag > Red

**Observed result**

Both rows show a Red flag. Flag menu: Red, Orange, Yellow, Green, Blue, Purple, Edit Flags. Selected total -110.00 (60+50).

**After reload**

not checked

**Notes**

A first checkbox click sometimes did not register; verify with aria-checked. Selection bar offered: Categorize (K), Flag, Clear/Mark as Uncleared (C), More.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: none |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations |

## Undo the bulk delete

Fixture: [`undo/undo_bulk_delete.json`](undo/undo_bulk_delete.json) · operation `undo` · captured 2026-12-15

**Starting state**

memo 6 and 5 deleted.

**UI steps**

1. Click Undo

**Observed result**

Both rows returned (flags and cleared state kept: cleared 890.00).

**After reload**

not checked

**Notes**

One Undo restored both rows.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations |

## View menu: date range preset and Show Running Balance

Fixture: [`view/date_range_and_running_balance.json`](view/date_range_and_running_balance.json) · operation `view` · captured 2026-12-15

**Starting state**

AUD Checking with 6 rows 14/12/2026, all uncleared: memo1 Grocer/Groceries 10; memo2 Grocer/Dining out 20; memo3 Cafe/Groceries 30; memo4 Cafe/Dining out 40; memo5 Grocer/Groceries 50; memo6 Cafe/Dining out 60; plus Starting Balance 1,000 reconciled-cleared. Header cleared 1,000, uncleared -210.

**UI steps**

1. View
2. Last Month
3. (menu closed; rows hidden, 'Some transactions are hidden by filters / View All')
4. View, Show Running Balance, This Month, Apply
5. later View, Show Running Balance off, Apply

**Observed result**

View menu has presets This Month / Last Month / Latest 3 Months / This Year / Last Year / All Dates, custom month/year selects, toggles Show Reconciled Transactions, Show Running Balance, Show Flags, Show Images, and Cancel/Apply. Last Month immediately hid all December rows. Running balance column showed 790,850,900,940,970,990,1000 from newest to oldest.

**After reload**

not checked

**Notes**

First attempt to click a toggle failed because the menu had closed after choosing Last Month (my driver note). The window also holds a view toggle-off at the end is OUTSIDE the marks. Whether the View choice is stored server-side is unverified.

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Not captured or blocked

- **bulk / delete_confirm_cancel** (uncaptured): Mislabelled window: the Delete went through immediately with NO confirmation dialog and deleted memo 6 and 5 rows; my Cancel click found no dialog. Ignore the slug.
- **export / export_selected_transactions** (uncaptured): Window only opened the Export dialog and cancelled; mislabelled
- **file_import / csv_import_first** (uncaptured): Superseded: captured as register/file_import/csv_import.
- **file_import / csv_import_visa** (uncaptured): Superseded: captured as register/file_import/csv_import.
