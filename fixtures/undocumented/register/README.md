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

## QFX file import (aud_import.qfx)

Fixture: [`file_import/qfx_import.json`](file_import/qfx_import.json) · operation `file_import` · captured 2026-12-14

**Starting state**

AUD Checking 1,000.00 Reconciled; QFX has 2 transactions dated 2026-12-09 and 2026-12-10, ACCTID AUD0001 type CHECKING, CURDEF CAD.

**UI steps**

1. File Import
2. drive.py upload aud_import.qfx
3. expanded '2 transactions will be skipped'
4. Cancel

**Observed result**

Dialog text: '0 transactions will be imported from CHECKING: **0001 into [Destination account]', 'No transactions to import', '2 transactions will be skipped'. Options: Import Memos, Swap Payee and Memo, Swap Inflow and Outflow, Remember setting for this account. Import button disabled. Why they were skipped is unverified (the dialog gave no per-row reason in visible text; possibly date before the account's starting-balance date or already known: unverified).

**After reload**

Cancelled; nothing imported; balance 1,000.00 after reload.

**Notes**

No rows imported, so approval state and rows not recorded. Parsing is a server request (POST /api/file_based_import/parsings). Same behaviour of a CHECKING account number masked as **0001.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/file_based_import/parsings` | 200 | - |
| 2 | `GET /api/file_based_import/accounts/{id}/setting` | 404 | - |
| 3 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 7 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 8 | `GET /api/v2/user` | 200 | - |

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
- **file_import / csv_import** (uncaptured): Upload accepted and the preview/mapping dialog opened, but the column-mapping and date-format controls are native <select> elements that drive.py cannot operate (click + type/arrows left them unchanged; the dialog kept showing 'No Transactions to import', 3 transactions skipped, Import disabled). No rows were imported.
- **file_import / csv_import_first** (uncaptured): drive.py upload sets the first input[type=file] on the page, which is the transaction row 'Add Image' input; app raised 'Image Upload Error ... .jpg, .png...'. No import happened.
- **file_import / csv_import_visa** (uncaptured): drive.py upload sets the first input[type=file] on the page, which is the transaction row 'Add Image' input; app raised 'Image Upload Error ... .jpg, .png...'. No import happened.
- **file_import / csv_reimport_duplicates** (uncaptured): Depends on csv_import, which could not complete (native selects not drivable).
