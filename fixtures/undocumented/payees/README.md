# Payees

Source: `ynab_web_undocumented`. Redacted observations of the YNAB web app made with ordinary UI actions on a synthetic test plan. They describe what was observed; they are not an API contract and are not for replaying private calls.

## Select 9 Unused Payees and Delete All

Fixture: [`cleanup/delete_unused_payees.json`](cleanup/delete_unused_payees.json) · operation `cleanup` · captured 2026-12-14

**Starting state**

Manage Payees (opened from the register's payee field > 'Manage Payees'): AUD Cafe, Employer, Grocer, Phone A, Phone B, Rec 1-3, Split Store, Store (+ Transfer Payees); 9 shown as unused.

**UI steps**

1. Select 9 Unused Payees
2. Delete All

**Observed result**

Panel text '9 Payees Selected' with 'Delete All'; clicking Delete All removed them at once (no confirmation dialog); only 'AUD Store' (used) remained in the Payees list.

**After reload**

Reloaded later; manager not reopened.

**Notes**

Cleanup requested by spec. Residue-by-design: AUD Cafe, Employer, Grocer, Phone A/B, Rec 1-3, Split Store were deleted. Not undone.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees; response: none |

## Combine AUD Phone A and AUD Phone B, Undo, Redo, Undo

Fixture: [`combine/combine_two_payees.json`](combine/combine_two_payees.json) · operation `combine` · captured 2026-12-14

**Starting state**

Manage Payees (opened from the register's payee field > 'Manage Payees'): AUD Cafe, Employer, Grocer, Phone A, Phone B, Rec 1-3, Split Store, Store (+ Transfer Payees); 9 shown as unused.

**UI steps**

1. Select AUD Phone A, tick AUD Phone B
2. Combine
3. panel Undo
4. panel Redo
5. panel Undo

**Observed result**

Combine merged both into one payee (list shows one 'AUD Phone A'; text: combining also combines renaming and categorization rules; no confirmation dialog). Undo restored both payees, Redo recombined, final Undo restored both.

**After reload**

Not reloaded after; both payees present after the final Undo.

**Notes**

PAYEE-03. Whether those payees had transactions is unverified (they were selected from the AUD payee list only). Window contains some Undo clicks on a stale index that landed on a payee row (selected AUD Cafe); harmless.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees; response: none |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees; response: none |
| 3 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees; response: none |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees; response: none |

## Set each flag colour on a transaction; rename a flag

Fixture: [`flags/set_flag_colors.json`](flags/set_flag_colors.json) · operation `flags` · captured 2026-12-14

**Starting state**

AUD Checking with one seed transaction AUD Store 10.00 'AUD memo flag' (created outside the window)

**UI steps**

1. tick transaction
2. Flag toolbar button
3. Red / Orange / Yellow / Green / Blue / Purple in turn
4. Flag > Edit Flags
5. type 'AUD Red Label' in the Red field
6. Done

**Observed result**

The Flag menu lists Red, Orange, Yellow, Green, Blue, Purple and Edit Flags. After editing, the Red entry read 'AUD Red Label'. Whether each colour appeared on the row is unverified: the register flag column was not visible in my screenshot (Show Flags was toggled in View and its final state was not confirmed).

**After reload**

Flag name change persisted in the menu until I cleared the field (clearing restored 'Red').

**Notes**

FLAG-01 (partial). Each action produced a small POST /api/v1/catalog. Filtering by flag NOT captured: no filter control found (uncaptured). The rename was in this window, not rename_and_filter. Restore: field cleared, seed transaction deleted.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: none |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: none |
| 3 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: none |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: none |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: none |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: none |
| 7 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_settings; response: none |

## Hide and unhide AUD Grocer

Fixture: [`hide/hide_unhide_payee.json`](hide/hide_unhide_payee.json) · operation `hide` · captured 2026-12-14

**Starting state**

Manage Payees (opened from the register's payee field > 'Manage Payees'): AUD Cafe, Employer, Grocer, Phone A, Phone B, Rec 1-3, Split Store, Store (+ Transfer Payees); 9 shown as unused.

**UI steps**

1. Select AUD Grocer
2. Hide
3. Select AUD Grocer (now under Hidden Payees)
4. Unhide

**Observed result**

After Hide the payee moved from Payees to a 'Hidden Payees' group (with note that hidden payees are not suggested when typing or listed when adding a transaction). Unhide moved it back to Payees.

**After reload**

Not checked.

**Notes**

Requirement PAYEE-02 (hide). Hide/unhide produced POST /api/v1/catalog syncs. Suggestion behaviour not tested (unverified).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees; response: none |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees; response: none |

## Rename AUD Grocer to AUD Grocer R and back

Fixture: [`rename/rename_and_back.json`](rename/rename_and_back.json) · operation `rename` · captured 2026-12-14

**Starting state**

Manage Payees (opened from the register's payee field > 'Manage Payees'): AUD Cafe, Employer, Grocer, Phone A, Phone B, Rec 1-3, Split Store, Store (+ Transfer Payees); 9 shown as unused.

**UI steps**

1. Add Transaction row > payee field > Manage Payees
2. Select AUD Grocer
3. fill name field 'AUD Grocer R' + Enter
4. fill 'AUD Grocer' + Enter

**Observed result**

The list entry and the editor name changed to 'AUD Grocer R' on Enter, then back to 'AUD Grocer'. Panel also shows an auto-categorize explanation ('last 3 transactions for this payee'), a 'Do not auto-categorize <payee>' option, a 'Contains/Is' renaming-rule row with 'Add a renaming rule', Hide, Delete, panel Undo/Redo and Done.

**After reload**

Not separately reloaded.

**Notes**

Requirements PAYEE-01, PAYEE-04 (controls only). Mutations went as small POST /api/v1/catalog requests (~1000-byte form bodies); content not inspected. Typing then Done-without-Enter commit behaviour not tested.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees; response: none |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees; response: none |
| 3 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees; response: none |

## Not captured or blocked

- **auto_categorize / toggle_do_not_auto_categorize** (uncaptured): The 'Do not auto-categorize' control is shown as text but is not exposed as a clickable control to drive.py; nothing was clicked. Window is a no-op: ignore when building. PAYEE-02 auto-category setting not captured.
- **flags / rename_flag_and_filter** (uncaptured): No filter-by-flag control was found in the register (search box and View menu checked). The window only reopened the Flag menu: ignore when building.
- **renaming_rule / add_renaming_rule** (blocked): The rule row uses a native Contains/Is <select> that drive.py cannot operate; PAYEE-04 not exercised.
