# Views

Source: `ynab_web_undocumented`. Redacted observations of the YNAB web app made with ordinary UI actions on a synthetic test plan. They describe what was observed; they are not an API contract and are not for replaying private calls.

## Collapse all

Fixture: [`collapse/collapse_all.json`](collapse/collapse_all.json) · operation `collapse` · captured 2026-12-14

**Starting state**

all expanded

**UI steps**

1. click 'Collapse all'

**Observed result**

All four groups collapsed; button became 'Expand all'.

**After reload**

After reload all groups still collapsed.

**Notes**

GRID-COLLAPSE-01. No first-party request recorded in the window (observation only). Restored with Expand all.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 6 | `GET /api/v2/user` | 200 | - |

## Collapse the Needs group

Fixture: [`collapse/collapse_group_needs.json`](collapse/collapse_group_needs.json) · operation `collapse` · captured 2026-12-14

**Starting state**

All groups expanded

**UI steps**

1. click 'Collapse Needs categories'

**Observed result**

Needs children hidden; group row remained with its totals; button became 'Expand Needs categories'.

**After reload**

Collapsed state persisted after reload.

**Notes**

GRID-COLLAPSE-01. No first-party request recorded in the window (observation only).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 6 | `GET /api/v2/user` | 200 | - |

## Expand the Needs group

Fixture: [`collapse/expand_group_needs.json`](collapse/expand_group_needs.json) · operation `collapse` · captured 2026-12-14

**Starting state**

Needs collapsed

**UI steps**

1. click 'Expand Needs categories'

**Observed result**

Child rows back.

**After reload**

n/a

**Notes**

GRID-COLLAPSE-01. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Theme Dark

Fixture: [`display/dark_theme.json`](display/dark_theme.json) · operation `display` · captured 2026-12-15

**Starting state**

Display Options dialog (Settings > Display Options): Theme (Default / Dark / Match System), Progress Bars (On / Off), Balance Style (Default / Differentiate Without Color), buttons Cancel and Apply. Original setting: Theme Dark, Progress Bars On, Balance Style Default. It is a dialog (no /settings path). Theme Match System; Progress Bars and Balance Style restored to On/Default beforehand (unmarked).

**UI steps**

1. Settings
2. Display Options
3. Dark
4. Apply

**Observed result**

Theme set to Dark (the original value).

**After reload**

Dialog after reload: Dark, On, Default.

**Notes**

VIEW-04. Original setting was already Dark, so this restores it. Local shot taken. Preview fixture: syncCatalogData first.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 8 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 9 | `GET /api/v2/user` | 200 | - |

## Balance Style: Differentiate Without Color

Fixture: [`display/differentiate_without_color.json`](display/differentiate_without_color.json) · operation `display` · captured 2026-12-15

**Starting state**

Display Options dialog (Settings > Display Options): Theme (Default / Dark / Match System), Progress Bars (On / Off), Balance Style (Default / Differentiate Without Color), buttons Cancel and Apply. Original setting: Theme Dark, Progress Bars On, Balance Style Default. It is a dialog (no /settings path). Theme Match System at start.

**UI steps**

1. Settings
2. Display Options
3. Differentiate Without Color
4. Apply

**Observed result**

Balance Style radio changed to Differentiate Without Color and was applied.

**After reload**

Dialog after reload: Theme Match System, Progress Bars On, Balance Style Differentiate Without Color.

**Notes**

VIEW-04. Local shot taken. Preview fixture's primary request is getInitialUserData (from my reload inside the window); the settings save is the syncCatalogData in other_exchanges.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 6 | `GET /api/v2/user` | 200 | - |

## Hide Amounts from the Settings menu

Fixture: [`display/hide_amounts.json`](display/hide_amounts.json) · operation `display` · captured 2026-12-15

**Starting state**

Main plan, Dec 2026. Baseline: AUD Checking 1,000.00; AUD Car Loan -500.00; AUD Visa 0.00; AUD Mastercard 0.00; RTA 1,000.00. Order: Credit Card Payments(AUD Visa, AUD Mastercard, AUD LOC); Bills(Rent/Mortgage, Phone & Internet, Utilities); Needs(Groceries, Transportation, Health & Personal Care, Emergency fund); Wants(Dining out, Entertainment, Vacation, Stuff I forgot to plan for).

**UI steps**

1. Clicked Settings
2. Clicked Hide Amounts
3. Opened the AUD Checking register
4. Opened Reflect
5. Back to Plan
6. Reloaded

**Observed result**

No dialog. Every amount became a masked placeholder (dollar sign followed by bullet characters): sidebar balances and CLOSED accounts, plan grid (Assigned, Activity, Available, RTA and the inspector), the AUD Checking register (inflow cell), Reflect (totals, percentages, sign kept for negatives). 0 unmasked amounts counted by text on Plan, register and Reflect. Banner: 'Changes to amounts will not be saved.' with an Unhide button and a referral link (not clicked).

**After reload**

Still hidden after reload (banner and masking present).

**Notes**

VIEW-05. Unverified whether the hidden flag is saved server-side or client-side. Preview fixture: the click is followed by a syncCatalogData request (plus syncFamilyData/syncBudgetData, and a getInitialUserData from my reload inside the window). Unverified that the hidden flag is the thing synced.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 6 | `GET /api/v2/user` | 200 | - |

## Edit an assigned amount while amounts are hidden

Fixture: [`display/hide_amounts_edit_assigned.json`](display/hide_amounts_edit_assigned.json) · operation `display` · captured 2026-12-15

**Starting state**

Main plan, Dec 2026. Baseline: AUD Checking 1,000.00; AUD Car Loan -500.00; AUD Visa 0.00; AUD Mastercard 0.00; RTA 1,000.00. Order: Credit Card Payments(AUD Visa, AUD Mastercard, AUD LOC); Bills(Rent/Mortgage, Phone & Internet, Utilities); Needs(Groceries, Transportation, Health & Personal Care, Emergency fund); Wants(Dining out, Entertainment, Vacation, Stuff I forgot to plan for). Amounts hidden.

**UI steps**

1. Clicked Vacation's masked Assigned cell
2. Typed 5
3. Pressed Enter

**Observed result**

Cell stayed masked. After Unhide Vacation Assigned was 0.00 and RTA 1,000.00, so the edit was not saved.

**After reload**

Baseline after reload.

**Notes**

VIEW-05. Matches the banner text. Whether the first-party request was suppressed: see preview fixture. No first-party request was captured in this window (observation, not a claim the feature is client-only). Preview fixture has no request.

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Progress Bars Off

Fixture: [`display/progress_bars_off.json`](display/progress_bars_off.json) · operation `display` · captured 2026-12-14

**Starting state**

Progress Bars On

**UI steps**

1. click tab 'Progress Bars Off'

**Observed result**

Inline bars and target status hints removed; amounts unchanged (Groceries 10/0/10).

**After reload**

Off retained after reload.

**Notes**

DISPLAY-BARS-01. The two segmented icons at the grid's top right are these tabs (no separate density control). No first-party request recorded in the window (observation only).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 6 | `GET /api/v2/user` | 200 | - |

## Progress Bars Off from the dialog

Fixture: [`display/progress_bars_off_dialog.json`](display/progress_bars_off_dialog.json) · operation `display` · captured 2026-12-15

**Starting state**

Display Options dialog (Settings > Display Options): Theme (Default / Dark / Match System), Progress Bars (On / Off), Balance Style (Default / Differentiate Without Color), buttons Cancel and Apply. Original setting: Theme Dark, Progress Bars On, Balance Style Default. It is a dialog (no /settings path). Theme Match System, Differentiate on.

**UI steps**

1. Settings
2. Display Options
3. Progress Bars Off
4. Apply

**Observed result**

Progress Bars changed to Off; the plan toolbar tab 'Progress Bars Off' became selected.

**After reload**

Still Off after reload.

**Notes**

VIEW-04. The plan toolbar tabs and the dialog share one setting. A first marked attempt clicked a stale index and changed nothing; the slug was recaptured. Preview fixture's primary request is getInitialUserData (my reload); the syncCatalogData in other_exchanges is the save.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 6 | `GET /api/v2/user` | 200 | - |

## Progress Bars On

Fixture: [`display/progress_bars_on.json`](display/progress_bars_on.json) · operation `display` · captured 2026-12-14

**Starting state**

Off

**UI steps**

1. click tab 'Progress Bars On'

**Observed result**

Bars and hints back.

**After reload**

On retained after reload.

**Notes**

DISPLAY-BARS-01. No first-party request recorded in the window (observation only).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 6 | `GET /api/v2/user` | 200 | - |

## Theme Default

Fixture: [`display/theme_default.json`](display/theme_default.json) · operation `display` · captured 2026-12-15

**Starting state**

Display Options dialog (Settings > Display Options): Theme (Default / Dark / Match System), Progress Bars (On / Off), Balance Style (Default / Differentiate Without Color), buttons Cancel and Apply. Original setting: Theme Dark, Progress Bars On, Balance Style Default. It is a dialog (no /settings path). 

**UI steps**

1. Settings
2. Display Options
3. Theme Default
4. Apply

**Observed result**

Theme changed from Dark to Default (light); progress bars and balance style unchanged.

**After reload**

Reopened dialog after reload: Theme Default.

**Notes**

VIEW-04. Local shot taken. Request recorded: see preview fixture. Preview fixture: syncCatalogData.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |

## Theme Match System

Fixture: [`display/theme_match_system.json`](display/theme_match_system.json) · operation `display` · captured 2026-12-15

**Starting state**

Display Options dialog (Settings > Display Options): Theme (Default / Dark / Match System), Progress Bars (On / Off), Balance Style (Default / Differentiate Without Color), buttons Cancel and Apply. Original setting: Theme Dark, Progress Bars On, Balance Style Default. It is a dialog (no /settings path). Theme Default at start.

**UI steps**

1. Settings
2. Display Options
3. Match System
4. Apply

**Observed result**

Theme radio Match System selected and applied.

**After reload**

Not reloaded right after; the reload done after the next scenario showed Match System still selected.

**Notes**

VIEW-04. Reload check was not run for this one separately; the next scenario's reload (after differentiate) showed Match System still selected. Preview fixture: syncCatalogData.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |

## Unhide amounts

Fixture: [`display/unhide_amounts.json`](display/unhide_amounts.json) · operation `display` · captured 2026-12-15

**Starting state**

Main plan, Dec 2026. Baseline: AUD Checking 1,000.00; AUD Car Loan -500.00; AUD Visa 0.00; AUD Mastercard 0.00; RTA 1,000.00. Order: Credit Card Payments(AUD Visa, AUD Mastercard, AUD LOC); Bills(Rent/Mortgage, Phone & Internet, Utilities); Needs(Groceries, Transportation, Health & Personal Care, Emergency fund); Wants(Dining out, Entertainment, Vacation, Stuff I forgot to plan for). Amounts hidden.

**UI steps**

1. Clicked Unhide in the banner

**Observed result**

Banner gone; all values exactly the baseline (Checking 1,000.00, Car Loan -500.00, Visa 0.00, Mastercard 0.00, RTA 1,000.00, Vacation 0.00).

**After reload**

Values same after reload.

**Notes**

VIEW-05. Preview fixture: syncBudgetData primary, syncCatalogData and syncFamilyData in the same window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |

## Filter chip: All

Fixture: [`filter_chips/all.json`](filter_chips/all.json) · operation `filter_chips` · captured 2026-12-14

**Starting state**

Setup: Vacation monthly 200 target (underfunded), Groceries assigned 10 (available 10), Dining out overspent 5 (AUD Grocer 5.00 spend)

**UI steps**

1. click chip 'All'

**Observed result**

all categories back

**After reload**

The active chip survives reload (observed with Snoozed).

**Notes**

VIEW-FILTER-01. Overspent chip appears only while a category is overspent. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Filter chip: Money Available

Fixture: [`filter_chips/money_available.json`](filter_chips/money_available.json) · operation `filter_chips` · captured 2026-12-14

**Starting state**

Setup: Vacation monthly 200 target (underfunded), Groceries assigned 10 (available 10), Dining out overspent 5 (AUD Grocer 5.00 spend)

**UI steps**

1. click chip 'Money Available'

**Observed result**

only Groceries; footer 'Some categories are hidden by your current view. View All'

**After reload**

The active chip survives reload (observed with Snoozed).

**Notes**

VIEW-FILTER-01. Overspent chip appears only while a category is overspent. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Filter chip: Overfunded

Fixture: [`filter_chips/overfunded.json`](filter_chips/overfunded.json) · operation `filter_chips` · captured 2026-12-14

**Starting state**

Setup: Vacation monthly 200 target (underfunded), Groceries assigned 10 (available 10), Dining out overspent 5 (AUD Grocer 5.00 spend)

**UI steps**

1. click chip 'Overfunded'

**Observed result**

empty: 'This view has no categories.' with View All Categories

**After reload**

The active chip survives reload (observed with Snoozed).

**Notes**

VIEW-FILTER-01. Overspent chip appears only while a category is overspent. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Filter chip: 1 Overspent

Fixture: [`filter_chips/overspent.json`](filter_chips/overspent.json) · operation `filter_chips` · captured 2026-12-14

**Starting state**

Setup: Vacation monthly 200 target (underfunded), Groceries assigned 10 (available 10), Dining out overspent 5 (AUD Grocer 5.00 spend)

**UI steps**

1. click chip '1 Overspent'

**Observed result**

grid shows only Wants > Dining out; footer 'Some categories are hidden by your current view. View All'

**After reload**

The active chip survives reload (observed with Snoozed).

**Notes**

VIEW-FILTER-01. Overspent chip appears only while a category is overspent. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Filter chip: Snoozed (nothing snoozed)

Fixture: [`filter_chips/snoozed_empty.json`](filter_chips/snoozed_empty.json) · operation `filter_chips` · captured 2026-12-14

**Starting state**

Setup: Vacation monthly 200 target (underfunded), Groceries assigned 10 (available 10), Dining out overspent 5 (AUD Grocer 5.00 spend)

**UI steps**

1. click chip 'Snoozed (nothing snoozed)'

**Observed result**

empty view

**After reload**

The active chip survives reload (observed with Snoozed).

**Notes**

VIEW-FILTER-01. Overspent chip appears only while a category is overspent. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Snoozed chip with a snoozed target

Fixture: [`filter_chips/snoozed_with_snoozed_target.json`](filter_chips/snoozed_with_snoozed_target.json) · operation `filter_chips` · captured 2026-12-14

**Starting state**

Vacation target snoozed

**UI steps**

1. click chip Snoozed

**Observed result**

Only Wants > Vacation shown (row with the snooze icon on Available).

**After reload**

Still filtered after reload.

**Notes**

VIEW-FILTER-01. No first-party request recorded in the window (observation only).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 6 | `GET /api/v2/user` | 200 | - |

## Filter chip: Underfunded

Fixture: [`filter_chips/underfunded.json`](filter_chips/underfunded.json) · operation `filter_chips` · captured 2026-12-14

**Starting state**

Setup: Vacation monthly 200 target (underfunded), Groceries assigned 10 (available 10), Dining out overspent 5 (AUD Grocer 5.00 spend)

**UI steps**

1. click chip 'Underfunded'

**Observed result**

Dining out (overspent) and Vacation; footer 'Some categories are hidden by your current view. View All'

**After reload**

The active chip survives reload (observed with Snoozed).

**Notes**

VIEW-FILTER-01. Overspent chip appears only while a category is overspent. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Next month arrow from Nov

Fixture: [`month_navigation/next_month.json`](month_navigation/next_month.json) · operation `month_navigation` · captured 2026-12-14

**Starting state**

Nov 2026

**UI steps**

1. click next month budget

**Observed result**

Dec 2026 (.../budget/202612).

**After reload**

n/a

**Notes**

VIEW-06. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Next month arrow from Dec

Fixture: [`month_navigation/next_month_again.json`](month_navigation/next_month_again.json) · operation `month_navigation` · captured 2026-12-14

**Starting state**

Dec 2026

**UI steps**

1. click next

**Observed result**

Jan 2027 (.../202701); a Today button appears.

**After reload**

n/a

**Notes**

VIEW-06. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Picker: jump to Jan 2027

Fixture: [`month_navigation/picker_jump_to_jan_2027.json`](month_navigation/picker_jump_to_jan_2027.json) · operation `month_navigation` · captured 2026-12-14

**Starting state**

Dec 2026

**UI steps**

1. click 'Dec 2026' title
2. click 'Jan 2027'

**Observed result**

Jan 2027, URL .../202701.

**After reload**

n/a

**Notes**

VIEW-06. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Picker: Mar 2027

Fixture: [`month_navigation/picker_jump_to_mar_2027.json`](month_navigation/picker_jump_to_mar_2027.json) · operation `month_navigation` · captured 2026-12-14

**Starting state**

Dec 2026

**UI steps**

1. click month title
2. Next Year
3. click Mar 2027

**Observed result**

Stayed on Dec 2026: only Nov 2026, Dec 2026 and Jan 2027 are enabled in the picker.

**After reload**

n/a

**Notes**

VIEW-06 boundary: months beyond Jan 2027 not selectable. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Picker: jump to Nov 2026

Fixture: [`month_navigation/picker_jump_to_nov_2026.json`](month_navigation/picker_jump_to_nov_2026.json) · operation `month_navigation` · captured 2026-12-14

**Starting state**

Jan 2027

**UI steps**

1. title
2. Previous Year
3. Nov 2026

**Observed result**

Nov 2026, URL .../202611, previous arrow disabled.

**After reload**

n/a

**Notes**

VIEW-06. One POST in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_monthly_budgets; response: none |

## Previous month arrow

Fixture: [`month_navigation/previous_month.json`](month_navigation/previous_month.json) · operation `month_navigation` · captured 2026-12-14

**Starting state**

Dec 2026

**UI steps**

1. click previous month budget

**Observed result**

Nov 2026 (URL .../budget/202611); previous arrow becomes disabled (Nov is the first month).

**After reload**

n/a

**Notes**

VIEW-06. One first-party POST in the window (month load).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_monthly_budgets, be_monthly_subcategory_budgets; response: be_monthly_budget_calculations |

## Today button

Fixture: [`month_navigation/today.json`](month_navigation/today.json) · operation `month_navigation` · captured 2026-12-14

**Starting state**

Jan 2027

**UI steps**

1. click Today

**Observed result**

Dec 2026.

**After reload**

n/a

**Notes**

VIEW-06. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Replace note text then Escape

Fixture: [`month_note/cancel_escape.json`](month_note/cancel_escape.json) · operation `month_note` · captured 2026-12-14

**Starting state**

Dec note two lines

**UI steps**

1. open note
2. type replacement 'AUD note replaced'
3. Escape

**Observed result**

Prior note retained.

**After reload**

After reload prior note retained.

**Notes**

VIEW-06. No first-party request recorded in the window (observation only). Window 05:33:19 earlier did nothing (selector miss).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 6 | `GET /api/v2/user` | 200 | - |

## Save a two-line Dec note

Fixture: [`month_note/save_two_lines_ok.json`](month_note/save_two_lines_ok.json) · operation `month_note` · captured 2026-12-14

**Starting state**

Dec note empty ('Enter a note...')

**UI steps**

1. click note
2. fill 'AUD note line 1'
3. shift+Enter
4. type 'AUD note line 2'
5. click OK

**Observed result**

Note shown in the header; Jan note stayed empty.

**After reload**

After reload Dec note retained; Jan empty.

**Notes**

VIEW-06. Note needs the OK button (clicking elsewhere does not save). Cleared afterwards. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_monthly_budgets; response: none |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Click the already-active custom chip

Fixture: [`saved_view/activate_view.json`](saved_view/activate_view.json) · operation `saved_view` · captured 2026-12-14

**Starting state**

AUD View B active

**UI steps**

1. click chip AUD View B

**Observed result**

Toggled back to All (grid full).

**After reload**

n/a

**Notes**

VIEW-01. Chip behaves as a toggle. No first-party request recorded in the window (observation only).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 6 | `GET /api/v2/user` | 200 | - |

## Create custom view AUD View A

Fixture: [`saved_view/create_view_groceries_vacation.json`](saved_view/create_view_groceries_vacation.json) · operation `saved_view` · captured 2026-12-14

**Starting state**

no custom views

**UI steps**

1. Views Menu > New View
2. name AUD View A
3. tick categories
4. Save

**Observed result**

Chip 'AUD View A' added and active; the first save had no checkbox ticked (clicks hit label), so the view was created with no categories selected and showed all rows.

**After reload**

n/a

**Notes**

VIEW-01. Custom view dialog 'Edit Custom View' lists categories by group with checkboxes. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_settings; response: none |

## Delete then Cancel in Manage Views

Fixture: [`saved_view/delete_click_then_cancel.json`](saved_view/delete_click_then_cancel.json) · operation `saved_view` · captured 2026-12-14

**Starting state**

AUD View B

**UI steps**

1. Delete
2. Cancel

**Observed result**

Delete reveals inline Cancel/Delete; Cancel returned to Edit View/Delete. View kept.

**After reload**

n/a

**Notes**

VIEW-03. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Delete view with confirmation then Done

Fixture: [`saved_view/delete_view_confirm_retry.json`](saved_view/delete_view_confirm_retry.json) · operation `saved_view` · captured 2026-12-14

**Starting state**

AUD View B

**UI steps**

1. Manage Views
2. Delete
3. Delete (confirm)
4. Done

**Observed result**

View removed, full grid restored; categories and amounts untouched.

**After reload**

After reload no custom view; all rows present.

**Notes**

VIEW-03 (T). One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_settings; response: none |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Edit view: rename to AUD View B and tick Groceries, Vacation

Fixture: [`saved_view/edit_rename_and_select_categories.json`](saved_view/edit_rename_and_select_categories.json) · operation `saved_view` · captured 2026-12-14

**Starting state**

AUD View A (no categories)

**UI steps**

1. Manage Views > Edit View
2. name AUD View B
3. tick Groceries and Vacation
4. Save

**Observed result**

Chip renamed AUD View B. Selected: Needs > Groceries and Wants > Vacation. Active grid shows only those two with their group rows; footer 'Some categories are hidden by your current view. View All'; summary panel stayed plan-wide.

**After reload**

Active view and filter survived reload and a month change.

**Notes**

VIEW-02 (the 'Edit View' toolbar button also appears when a custom view is active). One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_settings; response: none |

## New View dialog: Cancel

Fixture: [`saved_view/new_view_cancel.json`](saved_view/new_view_cancel.json) · operation `saved_view` · captured 2026-12-14

**Starting state**

no custom views

**UI steps**

1. Views Menu > New View
2. name 'AUD View A'
3. tick Groceries
4. Cancel

**Observed result**

Dialog closed; no view created.

**After reload**

n/a

**Notes**

VIEW-01. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Open Manage Views

Fixture: [`saved_view/open_manage_views.json`](saved_view/open_manage_views.json) · operation `saved_view` · captured 2026-12-14

**Starting state**

one custom view

**UI steps**

1. Views Menu > Manage Views

**Observed result**

Dialog with Edit View / Delete / New View / Done.

**After reload**

n/a

**Notes**

VIEW-02. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Not captured or blocked

- **display / dark_theme_differentiate_without_color** (uncaptured): Superseded: captured as views/display/dark_theme and views/display/differentiate_without_color.
- **display / hide_amounts_cancel** (uncaptured): The app has no Hide Amounts warning or Cancel; the click hides amounts at once.
- **month_navigation / picker_previous_month_nov** (uncaptured): selector miss; see picker_jump_to_nov_2026
- **month_navigation / today_from_picker_month** (uncaptured): no control present
- **month_note / save_two_lines** (uncaptured): no commit without OK
- **saved_view / delete_view_click_delete_then_cancel** (uncaptured): selector misses
- **saved_view / delete_view_confirm** (uncaptured): stale click target
