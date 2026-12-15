# Plan settings

Source: `ynab_web_undocumented`. Redacted observations of the YNAB web app made with ordinary UI actions on a synthetic test plan. They describe what was observed; they are not an API contract and are not for replaying private calls.

## New Plan form then Cancel

Fixture: [`create_plan/cancel.json`](create_plan/cancel.json) · operation `create_plan` · captured 2026-12-14

**Starting state**

Main plan active.

**UI steps**

1. plan selector
2. New Plan
3. Plan Name := 'Budgetify audit FS (synthetic)'
4. Cancel

**Observed result**

No plan created; still on the main plan.

**After reload**

Not reloaded separately.

**Notes**

PLAN-01 cancel. No first-party request seen. The New Plan dialog states 'Plans are always shared with your group manager.' (PLAN-06 disclosure).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Create a new plan with the default currency and date formats

Fixture: [`create_plan/new_plan_default_formats.json`](create_plan/new_plan_default_formats.json) · operation `create_plan` · captured 2026-12-14

**Starting state**

Signed in to the test account; another test plan open; the new plan does not exist yet.

**UI steps**

1. Open the plan switcher (plan name button, top left)
2. Click New Plan
3. Type the synthetic plan name "Budgetify audit (synthetic)"
4. Leave Currency, Currency Placement, Number Format and Date Format at the defaults the dialog offered (the request shows CAD, symbol first, 123,456.78, DD/MM/YYYY)
5. Click Create Plan

**Observed result**

The app switched to the new plan: no accounts, $0.00 Ready to Assign ("All Money Assigned"), default category groups Bills/Needs/Wants with template categories.

**After reload**

Not checked in this scenario.

**Notes**

POST /api/budgets created the plan with the dialog defaults, which were CAD and DD/MM/YYYY on this browser (not USD); the app then ran syncCatalogData, syncFamilyData and syncBudgetData for the new plan.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/budgets` | 201 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_budget, be_master_categories, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_monthly_budgets, be_onboarding_events; response: none |

## Create a second plan

Fixture: [`create_plan/second_plan_for_fresh_start.json`](create_plan/second_plan_for_fresh_start.json) · operation `create_plan` · captured 2026-12-14

**Starting state**

Only the main audit plan (plus other plans not opened).

**UI steps**

1. plan selector
2. New Plan
3. Plan Name := 'Budgetify audit FS (synthetic)'
4. Create Plan

**Observed result**

New plan opened: No Accounts, default category groups (Bills, Needs, Wants) all $0.00, header 'All Money Assigned' $0.00, Dec 2026.

**After reload**

Same after reload.

**Notes**

PLAN-01, PLAN-06 (dialog text 'Plans are always shared with your group manager.'). Request POST /api/budgets 201 plus /api/v1/catalog syncs.

**Public v1 API (#330, separate corpus)**

POST /plans is not in the public API (read: GET /plans)

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/budgets` | 201 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_budget, be_master_categories, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_monthly_budgets, be_onboarding_events; response: none |
| 6 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 8 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 9 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_budget, be_master_categories, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories |
| 10 | `GET /api/v2/user` | 200 | - |

## Change currency placement then Cancel

Fixture: [`display_formats/cancel.json`](display_formats/cancel.json) · operation `display_formats` · captured 2026-12-14

**Starting state**

Main plan 'Budgetify audit (synthetic)', Dec 2026, CAD, symbol before amount, 123,456.78, DD/MM/YYYY (30/12/2026). Sidebar AUD Checking $1,000.00, AUD Car Loan -$500.00, two cards $0.00, RTA $1,000.00.

**UI steps**

1. header Settings (plan menu, not Account Settings)
2. Plan Settings
3. Currency Placement := After amount (keyboard)
4. Cancel

**Observed result**

Grid and sidebar still showed $1,000.00 before-symbol.

**After reload**

Not reloaded separately.

**Notes**

PLAN-03 cancel. No first-party request seen.

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Symbol after + 123.456,78 + ISO dates in one save

Fixture: [`display_formats/combined_after_comma_iso.json`](display_formats/combined_after_comma_iso.json) · operation `display_formats` · captured 2026-12-14

**Starting state**

Main plan 'Budgetify audit (synthetic)', Dec 2026, CAD, symbol before amount, 123,456.78, DD/MM/YYYY (30/12/2026). Sidebar AUD Checking $1,000.00, AUD Car Loan -$500.00, two cards $0.00, RTA $1,000.00.

**UI steps**

1. header Settings (plan menu, not Account Settings)
2. Plan Settings
3. Currency Placement := After amount
4. Number Format := 123.456,78
5. Date Format := 2026-12-30
6. Apply Settings
7. reload
8. All Accounts
9. reopen Plan Settings
10. Cancel

**Observed result**

Sidebar/grid showed 1.000,00$, -500,00$; register showed 2026-12-14 and 1.000,00$. Reopened dialog showed CAD, After amount (123.456,78$), 123.456,78, 2026-12-30.

**After reload**

Persisted after reload and dialog reopen.

**Notes**

PLAN-03. Issue vectors -300 / -9750 / 2026-12-20 were not built here; observed values are the plan's own.

**Public v1 API (#330, separate corpus)**

GET /plans/{plan_id}/settings

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_budget; response: none |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 8 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 9 | `GET /api/v2/user` | 200 | - |

## Change currency

Fixture: [`display_formats/currency_change.json`](display_formats/currency_change.json) · operation `display_formats` · captured 2026-12-14

**Starting state**

Main plan 'Budgetify audit (synthetic)', Dec 2026, CAD, symbol before amount, 123,456.78, DD/MM/YYYY (30/12/2026). Sidebar AUD Checking $1,000.00, AUD Car Loan -$500.00, two cards $0.00, RTA $1,000.00.

**UI steps**

1. header Settings (plan menu, not Account Settings)
2. Plan Settings
3. Currency := previous option in the list (Cambodian Riel, KHR; symbol ៛)
4. Apply Settings
5. reload
6. All Accounts (register)

**Observed result**

Every amount showed with the ៛ symbol AFTER the number (1,000.00៛, -500.00៛) although Currency Placement had not been touched; register dates unchanged.

**After reload**

Format still applied after reload.

**Notes**

PLAN-03. Selects were changed with the keyboard. Only display changed; amounts identical. Whether the placement select itself was changed by the currency switch was not checked (unverified). Restoring CAD showed $ before the amount again.

**Public v1 API (#330, separate corpus)**

GET /plans/{plan_id}/settings

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_budget; response: none |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 8 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 9 | `GET /api/v2/user` | 200 | - |

## Symbol after amount

Fixture: [`display_formats/currency_placement_after.json`](display_formats/currency_placement_after.json) · operation `display_formats` · captured 2026-12-14

**Starting state**

Main plan 'Budgetify audit (synthetic)', Dec 2026, CAD, symbol before amount, 123,456.78, DD/MM/YYYY (30/12/2026). Sidebar AUD Checking $1,000.00, AUD Car Loan -$500.00, two cards $0.00, RTA $1,000.00.

**UI steps**

1. header Settings (plan menu, not Account Settings)
2. Plan Settings
3. Currency Placement := After amount (123,456.78$)
4. Apply Settings
5. reload
6. All Accounts (register)

**Observed result**

Sidebar, header, grid and register showed 1,000.00$, -500.00$, 0.00$.

**After reload**

Format still applied after reload.

**Notes**

PLAN-03. Selects were changed with the keyboard. Only display changed; amounts identical.

**Public v1 API (#330, separate corpus)**

GET /plans/{plan_id}/settings

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_budget; response: none |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 8 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 9 | `GET /api/v2/user` | 200 | - |

## Date format YYYY-MM-DD

Fixture: [`display_formats/date_format_iso.json`](display_formats/date_format_iso.json) · operation `display_formats` · captured 2026-12-14

**Starting state**

Main plan 'Budgetify audit (synthetic)', Dec 2026, CAD, symbol before amount, 123,456.78, DD/MM/YYYY (30/12/2026). Sidebar AUD Checking $1,000.00, AUD Car Loan -$500.00, two cards $0.00, RTA $1,000.00.

**UI steps**

1. header Settings (plan menu, not Account Settings)
2. Plan Settings
3. Date Format := 2026-12-30
4. Apply Settings
5. reload
6. All Accounts (register)

**Observed result**

Register dates showed 2026-12-14; amounts unchanged.

**After reload**

Format still applied after reload.

**Notes**

PLAN-03. Selects were changed with the keyboard. Only display changed; amounts identical.

**Public v1 API (#330, separate corpus)**

GET /plans/{plan_id}/settings

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_budget; response: none |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 8 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 9 | `GET /api/v2/user` | 200 | - |

## Number format 123.456,78

Fixture: [`display_formats/number_format_comma_decimal.json`](display_formats/number_format_comma_decimal.json) · operation `display_formats` · captured 2026-12-14

**Starting state**

Main plan 'Budgetify audit (synthetic)', Dec 2026, CAD, symbol before amount, 123,456.78, DD/MM/YYYY (30/12/2026). Sidebar AUD Checking $1,000.00, AUD Car Loan -$500.00, two cards $0.00, RTA $1,000.00.

**UI steps**

1. header Settings (plan menu, not Account Settings)
2. Plan Settings
3. Number Format := 123.456,78
4. Apply Settings
5. reload
6. All Accounts (register)

**Observed result**

Sidebar, grid, register showed $1.000,00, -$500,00, $0,00.

**After reload**

Format still applied after reload.

**Notes**

PLAN-03. Selects were changed with the keyboard. Only display changed; amounts identical.

**Public v1 API (#330, separate corpus)**

GET /plans/{plan_id}/settings

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_budget; response: none |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 8 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 9 | `GET /api/v2/user` | 200 | - |

## Restore combined format change

Fixture: [`display_formats/restore_combined.json`](display_formats/restore_combined.json) · operation `display_formats` · captured 2026-12-14

**Starting state**

State after combined change.

**UI steps**

1. header Settings (plan menu, not Account Settings)
2. Plan Settings
3. placement := Before
4. number := 123,456.78
5. date := 30/12/2026
6. Apply Settings
7. reload
8. reopen Plan Settings

**Observed result**

$1,000.00, -$500.00, 14/12/2026. Dialog showed CAD, Before amount, 123,456.78, 30/12/2026.

**After reload**

Restored after reload.

**Notes**

PLAN-03 restore.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_budget; response: none |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 8 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 9 | `GET /api/v2/user` | 200 | - |

## Restore after Change currency

Fixture: [`display_formats/restore_currency_change.json`](display_formats/restore_currency_change.json) · operation `display_formats` · captured 2026-12-14

**Starting state**

State after currency_change.

**UI steps**

1. header Settings (plan menu, not Account Settings)
2. Plan Settings
3. set the select(s) back
4. Apply Settings
5. reload

**Observed result**

Display back to $1,000.00 / -$500.00 (and DD/MM/YYYY register dates for the date change).

**After reload**

Restored after reload.

**Notes**

PLAN-03 restore.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_budget; response: none |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 8 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 9 | `GET /api/v2/user` | 200 | - |

## Restore after Symbol after amount

Fixture: [`display_formats/restore_currency_placement_after.json`](display_formats/restore_currency_placement_after.json) · operation `display_formats` · captured 2026-12-14

**Starting state**

State after currency_placement_after.

**UI steps**

1. header Settings (plan menu, not Account Settings)
2. Plan Settings
3. set the select(s) back
4. Apply Settings
5. reload

**Observed result**

Display back to $1,000.00 / -$500.00 (and DD/MM/YYYY register dates for the date change).

**After reload**

Restored after reload.

**Notes**

PLAN-03 restore.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_budget; response: none |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 8 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 9 | `GET /api/v2/user` | 200 | - |

## Restore after Date format YYYY-MM-DD

Fixture: [`display_formats/restore_date_format_iso.json`](display_formats/restore_date_format_iso.json) · operation `display_formats` · captured 2026-12-14

**Starting state**

State after date_format_iso.

**UI steps**

1. header Settings (plan menu, not Account Settings)
2. Plan Settings
3. set the select(s) back
4. Apply Settings
5. reload

**Observed result**

Display back to $1,000.00 / -$500.00 (and DD/MM/YYYY register dates for the date change).

**After reload**

Restored after reload.

**Notes**

PLAN-03 restore.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_budget; response: none |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 8 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 9 | `GET /api/v2/user` | 200 | - |

## Restore after Number format 123.456,78

Fixture: [`display_formats/restore_number_format_comma_decimal.json`](display_formats/restore_number_format_comma_decimal.json) · operation `display_formats` · captured 2026-12-14

**Starting state**

State after number_format_comma_decimal.

**UI steps**

1. header Settings (plan menu, not Account Settings)
2. Plan Settings
3. set the select(s) back
4. Apply Settings
5. reload

**Observed result**

Display back to $1,000.00 / -$500.00 (and DD/MM/YYYY register dates for the date change).

**After reload**

Restored after reload.

**Notes**

PLAN-03 restore.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_budget; response: none |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 8 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 9 | `GET /api/v2/user` | 200 | - |

## Export Plan dialog: Cancel

Fixture: [`export_plan/cancel.json`](export_plan/cancel.json) · operation `export_plan` · captured 2026-12-15

**Starting state**

AUD Checking 990.04, plan at import-review state.

**UI steps**

1. Settings menu
2. Export Plan
3. read dialog
4. Cancel

**Observed result**

Dialog Export Plan: Your data is just that—yours! All the requested data will be exported in CSV format so it is easy to open in other applications. Controls: Close, Dont show again checkbox, Cancel, Export. Cancel closed the dialog; no file appeared in Downloads.

**After reload**

n/a

**Notes**

Requirement EXPORT-01. The Settings menu also lists Plan Settings, Manage Payees, Edit Flags, Display Options, Export Plan, Make a Fresh Start (and links not touched). Cancel produced no first-party request.

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Export Plan: confirm download

Fixture: [`export_plan/confirm.json`](export_plan/confirm.json) · operation `export_plan` · captured 2026-12-15

**Starting state**

AUD Checking 990.04 with the imported rows in the register; other AUD accounts at baseline/closed residue.

**UI steps**

1. Settings menu
2. Export Plan
3. Export
4. drive.py downloads

**Observed result**

Browser downloaded one zip: YNAB Export - <plan name with parentheses removed> as of YYYY-MM-DD HH-MM.zip (here ... Budgetify audit synthetic  as of 2026-12-15 06-51.zip, two spaces after synthetic). It holds two CSV files named <plan> as of <date time> - Plan.csv and - Register.csv. Plan.csv headers: Month, Category Group/Category, Category Group, Category, Assigned, Activity, Available (27 data rows, months Nov 2026 and Dec 2026). Register.csv headers: Account, Flag, Date, Payee, Category Group/Category, Category Group, Category, Memo, Outflow, Inflow, Cleared (19 data rows across all accounts, 6 for AUD Checking). Files start with a UTF-8 BOM. Dates DD/MM/YYYY, amounts like $12.50 and $0.00, Cleared column values Cleared/Uncleared. AUD Checking rows in the export: 15/12 Aud Import Cafe 4.25 Cleared; 15/12 AUD Match Store 3.21 Cleared (Needs: Groceries); 15/12 Aud Qfx Refund 3.00 inflow; 15/12 Aud Import Refund 7.00 inflow; 14/12 Aud Import Store 12.50; 14/12 Starting Balance 1000.00 inflow Uncleared. These match the register rows, amounts and memos.

**After reload**

n/a

**Notes**

Requirement EXPORT-01. Differences from the screen: uncategorized outflows (Cafe, Import Store) export with empty category columns instead of This needs a category; Starting Balance appears as Uncleared. No Reconciled value appeared (the register Reconciled banner is separate). Rows for other accounts were counted but not printed. inv.py listed no request with export/zip/download in its path during the scenario (the file was produced with no first-party request that the recorder kept; unverified whether it is built client-side or fetched from another host).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_monthly_budgets; response: none |

## Open Make a Fresh Start then Cancel

Fixture: [`fresh_start/cancel.json`](fresh_start/cancel.json) · operation `fresh_start` · captured 2026-12-14

**Starting state**

FS plan: CASH $170.00 (cleared 200.00, uncleared -30.00), RTA $150.00, Groceries assigned 50.00 / activity -30.00 / available 20.00, Vacation '$200.00 needed eventually'.

**UI steps**

1. header Settings
2. Make a Fresh Start
3. Cancel

**Observed result**

Plan unchanged, still named 'Budgetify audit FS (synthetic)'. Dialog 'Make a Fresh Start': 'Starting fresh will let you start planning from today without having to set up a brand new plan. A copy of this plan will be archived in case you're not happy with the changes.' 'New Plan Name' / 'Don't worry - you can always edit it later.' 'Here's what you'll see in your Fresh Start: All your accounts. Linked accounts remain linked in the Fresh Start; Today's balance for your linked accounts. Unlinked accounts will start with a $0 balance for you to update with today's balance; Today's transactions in linked accounts; Scheduled transactions; Your category groups, categories, and targets. Your archived plan will retain: Transaction histories for your accounts; Category amounts.' Checkbox 'Stop importing transactions in my archived plan' with help 'If you plan to actively use both your Fresh Start plan and this archived plan, you may want to un-check this checkbox.' Buttons Cancel / Continue (Continue disabled until a name is entered).

**After reload**

Not reloaded separately; the plan was unchanged when Fresh Start was run next.

**Notes**

PLAN-04 cancel. Setup (outside marks): added unlinked checking 'AUD FS Checking' 200.00; assigned 50.00 to Groceries; Vacation custom 'Have a balance' target 200 with no due date; transaction AUD Grocer / Groceries outflow 30.00 dated 14/12/2026; monthly scheduled transaction AUD Grocer / Groceries 10.00 dated 15/01/2027; custom view 'AUD View' (Groceries, Vacation).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Fresh Start on a populated plan

Fixture: [`fresh_start/populated_plan.json`](fresh_start/populated_plan.json) · operation `fresh_start` · captured 2026-12-14

**Starting state**

FS plan: CASH $170.00 (cleared 200.00, uncleared -30.00), RTA $150.00, Groceries assigned 50.00 / activity -30.00 / available 20.00, Vacation '$200.00 needed eventually'.

**UI steps**

1. header Settings
2. Make a Fresh Start
3. New Plan Name := 'Budgetify audit FS (synthetic) fresh'
4. Continue

**Observed result**

App switched to the new plan 'Budgetify audit FS (synthetic) fresh'. New plan: AUD FS Checking $0.00 (register has a 'Starting Balance' 14/12/2026 inflow of $0.00; the 30.00 transaction is absent), scheduled 15/01/2027 AUD Grocer 10.00 present, RTA $0.00, all assigned/activity/available $0.00, same category groups/categories, Vacation target '$200.00 needed eventually' kept, custom view 'AUD View' kept. Old plan renamed 'Budgetify audit FS (synthetic) (Archived on 2026-12-14)' and keeps $170.00, both transactions, scheduled transaction, RTA $150.00, Groceries 50/-30/20 and the target.

**After reload**

New plan confirmed after reload; archived plan also reloaded and unchanged.

**Notes**

PLAN-04, PLAN-05 (custom Have a Balance 200 no-date target survived; only this target type tested). Requirement text says four accounts; this run used one unlinked account. Linked-account behaviour not testable (bank linking forbidden). Setup (outside marks): added unlinked checking 'AUD FS Checking' 200.00; assigned 50.00 to Groceries; Vacation custom 'Have a balance' target 200 with no due date; transaction AUD Grocer / Groceries outflow 30.00 dated 14/12/2026; monthly scheduled transaction AUD Grocer / Groceries 10.00 dated 15/01/2027; custom view 'AUD View' (Groceries, Vacation).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_monthly_budgets, be_onboarding_events; response: none |
| 2 | `POST /api/v1/catalog` `freshStartABudget` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_budget |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_scheduled_transactions, be_settings, be_subcategories, be_transactions |
| 7 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 8 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 9 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 10 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_scheduled_transactions, be_settings, be_subcategories, be_transactions |
| 11 | `GET /api/v2/user` | 200 | - |

## Type a new plan name then Cancel

Fixture: [`rename/cancel.json`](rename/cancel.json) · operation `rename` · captured 2026-12-14

**Starting state**

Main plan 'Budgetify audit (synthetic)', Dec 2026, CAD, symbol before amount, 123,456.78, DD/MM/YYYY (30/12/2026). Sidebar AUD Checking $1,000.00, AUD Car Loan -$500.00, two cards $0.00, RTA $1,000.00.

**UI steps**

1. header Settings (plan menu, not Account Settings)
2. Plan Settings
3. Plan Name := 'Budgetify audit (synthetic) AUD renamed'
4. Cancel

**Observed result**

Plan selector kept 'Budgetify audit (synthetic)'.

**After reload**

Not reloaded separately; later reads showed the old name.

**Notes**

PLAN-02, PLAN-CANCEL-01. No first-party request seen for this window.

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Apply Settings with an empty plan name

Fixture: [`rename/empty_name.json`](rename/empty_name.json) · operation `rename` · captured 2026-12-14

**Starting state**

Main plan 'Budgetify audit (synthetic)', Dec 2026, CAD, symbol before amount, 123,456.78, DD/MM/YYYY (30/12/2026). Sidebar AUD Checking $1,000.00, AUD Car Loan -$500.00, two cards $0.00, RTA $1,000.00.

**UI steps**

1. header Settings (plan menu, not Account Settings)
2. Plan Settings
3. clear Plan Name
4. Apply Settings

**Observed result**

Dialog stayed open with inline text 'The plan name is required.' under Plan Name; then closed with Cancel. Name unchanged.

**After reload**

Name unchanged.

**Notes**

PLAN-02 validation. Requests in the capture window have not been attributed to the submit (they may be background traffic).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |

## Rename plan back

Fixture: [`rename/rename_back.json`](rename/rename_back.json) · operation `rename` · captured 2026-12-14

**Starting state**

Plan named '... AUD renamed'.

**UI steps**

1. header Settings (plan menu, not Account Settings)
2. Plan Settings
3. Plan Name := 'Budgetify audit (synthetic)'
4. Apply Settings

**Observed result**

Plan selector showed the original name.

**After reload**

Original name shown after reload.

**Notes**

PLAN-02 restore.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_budget; response: none |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 5 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 8 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 9 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 10 | `GET /api/v2/user` | 200 | - |

## Rename plan

Fixture: [`rename/rename_plan.json`](rename/rename_plan.json) · operation `rename` · captured 2026-12-14

**Starting state**

Main plan 'Budgetify audit (synthetic)', Dec 2026, CAD, symbol before amount, 123,456.78, DD/MM/YYYY (30/12/2026). Sidebar AUD Checking $1,000.00, AUD Car Loan -$500.00, two cards $0.00, RTA $1,000.00.

**UI steps**

1. header Settings (plan menu, not Account Settings)
2. Plan Settings
3. Plan Name := 'Budgetify audit (synthetic) AUD renamed'
4. Apply Settings

**Observed result**

Plan selector showed the new name.

**After reload**

New name shown after reload.

**Notes**

PLAN-02. Sync traffic on POST /api/v1/catalog.

**Public v1 API (#330, separate corpus)**

GET /plans/{plan_id}/settings (read only; no public rename endpoint)

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_budget; response: none |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 5 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 8 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 9 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 10 | `GET /api/v2/user` | 200 | - |
