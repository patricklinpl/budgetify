# payees

Source: `ynab_web_undocumented`. Redacted observations of the YNAB web app made with ordinary UI actions on a synthetic test plan. They describe what was observed; they are not an API contract and are not for replaying private calls.

## Toggle back to Auto-categorize, then enter an AUD Store outflow

Fixture: [`auto_categorize/default_category_after_toggle_back.json`](auto_categorize/default_category_after_toggle_back.json) · operation `auto_categorize` · captured 2026-12-15

**Starting state**

AUD Store on Do not auto-categorize; one AUD Store 1.00 row with no category exists.

**UI steps**

1. Settings > Manage Payees > AUD Store
2. clicktext Auto-categorize based on payee history
3. Done
4. Add Transaction
5. payee AUD Store (Enter to pick)
6. observe category
7. outflow 1.00
8. Save

**Observed result**

The panel again showed YNAB will auto-select the category ... last 3 transactions ... Current default category: Wants: Vacation. In the new transaction the category field was filled automatically with Wants: Vacation as soon as the payee was chosen; after Save the row showed AUD Store, Wants: Vacation, outflow 1.00.

**After reload**

checked at end of batch

**Notes**

Requirement PAYEE-02. Compare with entry_when_do_not_auto_categorize where the category stayed empty. Residue: both AUD Store 1.00 rows deleted at the end; the Vacation outflow touched the Vacation category activity until deleted.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees; response: none |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Enter an AUD Store outflow while Do not auto-categorize is on

Fixture: [`auto_categorize/entry_when_do_not_auto_categorize.json`](auto_categorize/entry_when_do_not_auto_categorize.json) · operation `auto_categorize` · captured 2026-12-15

**Starting state**

AUD Store set to Do not auto-categorize (persisted after reload). AUD Checking 990.04.

**UI steps**

1. AUD Checking
2. Add Transaction
3. payee AUD Store (typed, Enter to pick the existing payee)
4. observe category field
5. outflow 1.00
6. Save

**Observed result**

The category field stayed empty (placeholder category) after choosing the payee; after Save the row showed AUD Store, category This needs a category, outflow 1.00.

**After reload**

checked at end of batch

**Notes**

Requirement PAYEE-02. Residue: this 1.00 row is deleted at the end.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Toggle Do not auto-categorize on payee AUD Store

Fixture: [`auto_categorize/toggle_do_not_auto_categorize.json`](auto_categorize/toggle_do_not_auto_categorize.json) · operation `auto_categorize` · captured 2026-12-15

**Starting state**

Manage Payees, AUD Store selected: Categorization radio on Auto-categorize based on payee history (text: YNAB will auto-select the category for new AUD Store transactions based on how the last 3 transactions were categorized; Current default category: Wants: Vacation). Other choices: Always use my choice, Do not auto-categorize.

**UI steps**

1. Settings > Manage Payees
2. type AUD Store in Find the payees
3. Select AUD Store
4. clicktext Do not auto-categorize (it is text, not listed by els)
5. reload
6. Settings > Manage Payees > filter AUD Store > Select AUD Store

**Observed result**

After the click the panel text changed to: Manually select the category for each transaction from AUD Store. This can be useful for multi-use payees, like Amazon or Walmart. The Current default category line disappeared. After reload and reopening the payee, the Do not auto-categorize choice (and the Manually select text) was still shown.

**After reload**

yes, the Do not auto-categorize setting persisted

**Notes**

Requirement PAYEE-02. A first exploratory click on this control happened outside a BEGIN/END window and was reverted by clicking Auto-categorize based on payee history; the scenario was then redone inside the window. Selected state is inferred from the visible text, not from a control state read.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees; response: none |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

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

## Add a Contains renaming rule to AUD Store

Fixture: [`renaming_rule/add_renaming_rule.json`](renaming_rule/add_renaming_rule.json) · operation `renaming_rule` · captured 2026-12-15

**Starting state**

Manage Payees, AUD Store selected, no renaming rule; Renaming section shows a Contains/Is select, a text input and Add a renaming rule button; text: Imported payees that match these rules will be renamed.

**UI steps**

1. Settings > Manage Payees > AUD Store
2. select left at Contains (read back: Contains)
3. fill rule text AUD Import Store
4. click Add a renaming rule
5. click Done
6. reload
7. Settings > Manage Payees > AUD Store

**Observed result**

After Add a renaming rule the list showed the rule (Contains, AUD Import Store, with a Remove renaming rule button) plus a new empty Contains rule row and an Add a renaming rule button. There was no separate Save: the rule was kept when Done was clicked. AUD Store now said Show 3 Transactions (rows of AUD Store). After reload the rule Contains AUD Import Store was still listed on AUD Store.

**After reload**

yes, the rule persisted

**Notes**

Requirement PAYEE-04. The inv.py listing for the 25 s after the click showed no non-catalog request; the rule save is expected inside the v1/catalog POSTs (unverified). The Undo button turned active after adding the rule.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payee_rename_conditions; response: none |

## Change the renaming rule from Contains to Is

Fixture: [`renaming_rule/change_to_is.json`](renaming_rule/change_to_is.json) · operation `renaming_rule` · captured 2026-12-15

**Starting state**

AUD Store rule: Contains AUD Import Store.

**UI steps**

1. Settings > Manage Payees > AUD Store
2. select the rule dropdown to Is (drive.py select; the control redraws, options read back current: Is)
3. Done
4. reload
5. reopen AUD Store

**Observed result**

The rule showed Is with text AUD Import Store; no confirmation or Save control. After reload the rule still read Is / AUD Import Store.

**After reload**

yes

**Notes**

Requirement PAYEE-04. Whether Is renames on exact match only was not exercised by a further import (the imported payee is exactly AUD Import Store, so it would match under both).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payee_rename_conditions; response: none |

## Delete the renaming rule

Fixture: [`renaming_rule/delete_rule.json`](renaming_rule/delete_rule.json) · operation `renaming_rule` · captured 2026-12-15

**Starting state**

AUD Store rule: Is AUD Import Store.

**UI steps**

1. Manage Payees > AUD Store
2. click Remove renaming rule
3. Done
4. reload
5. reopen AUD Store

**Observed result**

The rule row disappeared immediately (only an empty Contains rule row with Add a renaming rule remained). No confirmation dialog. After reload AUD Store showed no rule, only the empty row.

**After reload**

yes, the rule stayed deleted

**Notes**

Requirement PAYEE-04.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payee_rename_conditions; response: none |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |

## Import applies the renaming rule

Fixture: [`renaming_rule/import_applies_rule.json`](renaming_rule/import_applies_rule.json) · operation `renaming_rule` · captured 2026-12-15

**Starting state**

AUD Store has rule Contains AUD Import Store. The Aud Import Store row (AUD import 1, 12.50) was deleted first (setup). The other two imported rows (Cafe, Refund) remain.

**UI steps**

1. File Import
2. drive.py upload aud_g1.csv (saved mapping)
3. Import
4. OK

**Observed result**

Dialog Import Successful: 1 transaction has been successfully imported. 2 previously imported transactions have been matched. The restored row 14/12/2026 memo AUD import 1 12.50 outflow has payee AUD Store (not Aud Import Store) and category Wants: Vacation (AUD Store default category, auto-categorized). Cafe and Refund rows were matched, not duplicated. The new row is cleared and needs approval.

**After reload**

checked at end of batch

**Notes**

Requirement PAYEE-04. Duplicates are skipped by matching: only the deleted row was added. The category Wants: Vacation presumably comes from AUD Store auto-categorize; unverified. Residue: this row is deleted at the end.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/file_based_import/parsings` | 200 | - |
| 2 | `GET /api/file_based_import/accounts/{id}/setting` | 200 | - |
| 3 | `POST /api/file_based_import/accounts/{id}/enrichments` | 200 | - |
| 4 | `PUT /api/file_based_import/accounts/{id}/setting` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Not captured or blocked

- **flags / rename_flag_and_filter** (uncaptured): No filter-by-flag control was found in the register (search box and View menu checked). The window only reopened the Flag menu: ignore when building.
