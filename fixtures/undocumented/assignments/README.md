# Assignments

Source: `ynab_web_undocumented`. Redacted observations of the YNAB web app made with ordinary UI actions on a synthetic test plan. They describe what was observed; they are not an API contract and are not for replaying private calls.

## Assign 100 to Groceries (type, Enter)

Fixture: [`assign_amount/assign_enter.json`](assign_amount/assign_enter.json) · operation `assign_amount` · captured 2026-12-14

**Starting state**

Dec 2026, RTA 1,000.00, all category rows 0.00

**UI steps**

1. click Groceries Assigned cell
2. fill 100
3. key Enter

**Observed result**

Groceries assigned 100.00 / activity 0.00 / available 100.00; RTA 1,000.00 -> 900.00.

**After reload**

Saved value kept after reload (checked after the clear step baseline restored later).

**Notes**

MONEY-03/MONEY-02 prerequisite. One POST /api/v1/catalog (200) in the window.

**Public v1 API (#330, separate corpus)**

#330 categories/months

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Assign more than Ready to Assign

Fixture: [`assign_amount/assign_more_than_ready_to_assign.json`](assign_amount/assign_more_than_ready_to_assign.json) · operation `assign_amount` · captured 2026-12-14

**Starting state**

Dining out assigned 20, Groceries 80 (after cover), RTA 900.00

**UI steps**

1. click Dining out Assigned cell
2. fill 1000
3. Enter

**Observed result**

Dining out assigned 1,000.00; RTA became -80.00 and the header showed 'You assigned more than you have' with a Fix This button. No block or confirmation.

**After reload**

Reverted to 20 and RTA 900.00 straight after (outside the window).

**Notes**

Overassign allowed. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Type 99 in Groceries Assigned then Escape

Fixture: [`assign_amount/cancel_escape.json`](assign_amount/cancel_escape.json) · operation `assign_amount` · captured 2026-12-14

**Starting state**

Dec 2026, RTA 1,000.00, all category rows 0.00; Groceries 0/0/0

**UI steps**

1. click Groceries Assigned cell
2. type 99
3. key Escape

**Observed result**

Groceries stayed 0.00/0.00/0.00, RTA stayed 1,000.00.

**After reload**

not checked separately (nothing changed)

**Notes**

BUDGET-CANCEL-01 (Escape cancels the edit). No first-party request recorded in the window (observation only).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Clear Groceries assigned (60 -> 0)

Fixture: [`assign_amount/clear_to_zero.json`](assign_amount/clear_to_zero.json) · operation `assign_amount` · captured 2026-12-14

**Starting state**

Groceries 60/0/60, RTA 940.00

**UI steps**

1. click Assigned cell
2. fill 0
3. Enter

**Observed result**

Groceries 0/0/0, RTA 1,000.00. Recent Moves gained 'removed 60.00 from Groceries'.

**After reload**

After drive.py reload: Groceries 0/0/0, RTA 1,000.00.

**Notes**

MONEY-03. Entering 0 is a normal edit, no validation message. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Edit Groceries assigned 100 -> 60

Fixture: [`assign_amount/edit_amount.json`](assign_amount/edit_amount.json) · operation `assign_amount` · captured 2026-12-14

**Starting state**

Groceries 100/0/100, RTA 900.00

**UI steps**

1. click Assigned cell
2. fill 60
3. Enter

**Observed result**

Assigned 60.00, available 60.00, RTA 940.00. Recent Moves gained 'removed 40.00 from Groceries (Dec 2026)'.

**After reload**

Not reloaded here; state after clear step reloaded to baseline.

**Notes**

MONEY-03. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Header Assign menu > Underfunded opens a preview

Fixture: [`auto_assign/assign_menu_underfunded.json`](auto_assign/assign_menu_underfunded.json) · operation `auto_assign` · captured 2026-12-14

**Starting state**

As above

**UI steps**

1. click header 'Assign' menu (tabs Auto / Manually)
2. click 'Underfunded $200.00'

**Observed result**

Dialog 'Auto-Assign Preview: Underfunded': '1 category will be fully funded', Wants > Vacation +200.00, buttons Cancel / Assign Money.

**After reload**

n/a

**Notes**

The Auto tab lists Underfunded, Assigned Last Month, Spent Last Month, Average Assigned, Average Spent, Reset Available Amounts, Reset Assigned Amounts, each with a total. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Plan summary Auto-Assign: Underfunded button

Fixture: [`auto_assign/plan_summary_underfunded.json`](auto_assign/plan_summary_underfunded.json) · operation `auto_assign` · captured 2026-12-14

**Starting state**

Nothing selected, Vacation underfunded 200, RTA 1,000.00

**UI steps**

1. click 'Underfunded $200.00' in the summary panel

**Observed result**

Nothing changed by itself: no money moved (RTA 1,000.00). A confirm step is needed; see assign_menu_underfunded.

**After reload**

n/a

**Notes**

TARGET-07. No first-party request recorded in the window (observation only). Possibly the click only focused the panel (unverified).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Confirm the Auto-Assign preview (Assign Money)

Fixture: [`auto_assign/underfunded_preview_assign_money.json`](auto_assign/underfunded_preview_assign_money.json) · operation `auto_assign` · captured 2026-12-14

**Starting state**

Vacation target monthly 200, assigned 0, RTA 1,000.00

**UI steps**

1. Assign menu
2. Underfunded
3. Assign Money

**Observed result**

Vacation assigned 200.00 'Funded'; RTA 800.00. Toolbar Undo then restored 0 / RTA 1,000.00.

**After reload**

no reload

**Notes**

TARGET-07. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |

## Cancel the Auto-Assign preview

Fixture: [`auto_assign/underfunded_preview_cancel.json`](auto_assign/underfunded_preview_cancel.json) · operation `auto_assign` · captured 2026-12-14

**Starting state**

Preview dialog open

**UI steps**

1. click Cancel

**Observed result**

Dialog closed, nothing assigned (Vacation 0.00, RTA 1,000.00).

**After reload**

n/a

**Notes**

No write. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Cover overspending popover then Cancel

Fixture: [`cover_overspending/cancel.json`](cover_overspending/cancel.json) · operation `cover_overspending` · captured 2026-12-14

**Starting state**

Dining out assigned 0, activity -20.00 (AUD Grocer spend on AUD Checking), available -20.00 (row 'Overspent. $20.00 of $0.00'); Groceries 100/0/100; RTA 900.00

**UI steps**

1. click Dining out Available
2. pick Groceries in 'Cover overspending from'
3. click Cancel

**Observed result**

No change.

**After reload**

n/a

**Notes**

MONEY-04 cancel. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Cover Dining out overspending from Groceries

Fixture: [`cover_overspending/cover_from_category.json`](cover_overspending/cover_from_category.json) · operation `cover_overspending` · captured 2026-12-14

**Starting state**

As above

**UI steps**

1. click Dining out Available
2. pick Groceries
3. click OK

**Observed result**

Groceries assigned 80/available 80; Dining out assigned 20, activity -20, available 0 ('Fully Spent'). RTA 900.00 and AUD Checking 980.00 unchanged by the move.

**After reload**

After reload the moved state remained.

**Notes**

MONEY-04 (T). One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Move Money popover then Cancel

Fixture: [`move_money/cancel.json`](move_money/cancel.json) · operation `move_money` · captured 2026-12-14

**Starting state**

Dec Groceries 100/0/100, Dining 0

**UI steps**

1. click Groceries Available
2. fill 30
3. pick destination Dining out
4. click Cancel

**Observed result**

No change: Groceries 100, Dining 0, RTA 900.00.

**After reload**

n/a

**Notes**

Popover 'Move' has amount and a destination combobox (Ready to Assign, Payment to <card>, every category with its available). No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Move 30 from Groceries to Dining out

Fixture: [`move_money/move_between_categories.json`](move_money/move_between_categories.json) · operation `move_money` · captured 2026-12-14

**Starting state**

Groceries 100/0/100, Dining 0/0/0, RTA 900.00

**UI steps**

1. click Groceries Available
2. fill 30
3. pick Dining out
4. click OK

**Observed result**

Groceries assigned 70/available 70; Dining out assigned 30/available 30; RTA unchanged 900.00. Recent Moves: 'moved $30.00 from Groceries DEC 2026 to Dining out DEC 2026'.

**After reload**

After reload: Groceries 70, Dining 30, RTA 900.00.

**Notes**

MONEY-03/MONEY-04. The move changes both categories' Assigned. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Same category purchase on AUD Mastercard 100

Fixture: [`multi_card/mastercard_purchase_dated_dec01_entered_second.json`](multi_card/mastercard_purchase_dated_dec01_entered_second.json) · operation `multi_card` · captured 2026-12-14

**Starting state**

after Visa purchase

**UI steps**

1. open AUD Mastercard register
2. Add Transaction AUD Store / Vacation / 100 / 01/12/2026
3. Save

**Observed result**

Vacation 150/-200/-50 overspent; Visa payment 50, Mastercard payment 100.

**After reload**

n/a

**Notes**

MONEY-01: the earlier-dated purchase (Mastercard) is funded first although it was entered second. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Shared category assigned 125: card payment categories

Fixture: [`multi_card/reassign_shared_category_125.json`](multi_card/reassign_shared_category_125.json) · operation `multi_card` · captured 2026-12-14

**Starting state**

Vacation has no cash purchases; AUD Visa purchase 100.00 dated 10/12/2026 entered first, AUD Mastercard purchase 100.00 dated 01/12/2026 entered second, both category Vacation (payee AUD Store). RTA after funding 150: 750.00.

**UI steps**

1. set Vacation Assigned to 125
2. Enter

**Observed result**

Vacation available -75; AUD Visa payment available 25.00; AUD Mastercard payment available 100.00; RTA 875.00.

**After reload**

n/a

**Notes**

MONEY-01/02 vector (A=Visa, B=Mastercard): 150->50/100, 50->0/50, 125->25/100, 200->100/100 all match the issue table exactly. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Shared category assigned 150: card payment categories

Fixture: [`multi_card/reassign_shared_category_150.json`](multi_card/reassign_shared_category_150.json) · operation `multi_card` · captured 2026-12-14

**Starting state**

Vacation has no cash purchases; AUD Visa purchase 100.00 dated 10/12/2026 entered first, AUD Mastercard purchase 100.00 dated 01/12/2026 entered second, both category Vacation (payee AUD Store). RTA after funding 150: 750.00.

**UI steps**

1. set Vacation Assigned to 150
2. Enter

**Observed result**

Vacation available -50; AUD Visa payment available 50.00; AUD Mastercard payment available 100.00; RTA 850.00.

**After reload**

n/a

**Notes**

MONEY-01/02 vector (A=Visa, B=Mastercard): 150->50/100, 50->0/50, 125->25/100, 200->100/100 all match the issue table exactly. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Shared category assigned 200: card payment categories

Fixture: [`multi_card/reassign_shared_category_200.json`](multi_card/reassign_shared_category_200.json) · operation `multi_card` · captured 2026-12-14

**Starting state**

Vacation has no cash purchases; AUD Visa purchase 100.00 dated 10/12/2026 entered first, AUD Mastercard purchase 100.00 dated 01/12/2026 entered second, both category Vacation (payee AUD Store). RTA after funding 150: 750.00.

**UI steps**

1. set Vacation Assigned to 200
2. Enter

**Observed result**

Vacation available 0; AUD Visa payment available 100.00; AUD Mastercard payment available 100.00; RTA 800.00.

**After reload**

n/a

**Notes**

MONEY-01/02 vector (A=Visa, B=Mastercard): 150->50/100, 50->0/50, 125->25/100, 200->100/100 all match the issue table exactly. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Shared category assigned 50: card payment categories

Fixture: [`multi_card/reassign_shared_category_50.json`](multi_card/reassign_shared_category_50.json) · operation `multi_card` · captured 2026-12-14

**Starting state**

Vacation has no cash purchases; AUD Visa purchase 100.00 dated 10/12/2026 entered first, AUD Mastercard purchase 100.00 dated 01/12/2026 entered second, both category Vacation (payee AUD Store). RTA after funding 150: 750.00.

**UI steps**

1. set Vacation Assigned to 50
2. Enter

**Observed result**

Vacation available -150; AUD Visa payment available 0.00; AUD Mastercard payment available 50.00; RTA 950.00.

**After reload**

n/a

**Notes**

MONEY-01/02 vector (A=Visa, B=Mastercard): 150->50/100, 50->0/50, 125->25/100, 200->100/100 all match the issue table exactly. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Vacation (assigned 150) purchase on AUD Visa 100

Fixture: [`multi_card/visa_purchase_dated_dec10_entered_first.json`](multi_card/visa_purchase_dated_dec10_entered_first.json) · operation `multi_card` · captured 2026-12-14

**Starting state**

Vacation 150/0/150; Visa and Mastercard payment categories 0

**UI steps**

1. open AUD Visa register
2. Add Transaction: AUD Store / Vacation / outflow 100 / date 10/12/2026
3. Save

**Observed result**

Vacation 150/-100/50. AUD Visa payment category available 50 (= funded spend); Mastercard 0. RTA 750.00.

**After reload**

n/a

**Notes**

MONEY-01/02 (first purchase). One POST /api/v1/catalog (200) in the window. Fixture uses December dates instead of Nov20/Nov10.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Quick-assign Assigned Last Month

Fixture: [`quick_assign/assigned_last_month.json`](quick_assign/assigned_last_month.json) · operation `quick_assign` · captured 2026-12-14

**Starting state**

Jan 2027: Groceries 0/0/60.00 (Dec: assigned 100.00, one 40.00 AUD Grocer spend on AUD Checking), RTA 900.00; category inspector Auto-Assign section open

**UI steps**

1. select Groceries
2. click 'Assigned Last Month' button in inspector Auto-Assign

**Observed result**

Groceries Jan assigned 100.00 (button label 100.00), Jan available 160.00 (60 carry + 100), RTA 900 -> 800. Reset to 0 afterwards (outside window).

**After reload**

Not reloaded; the reset returned to Groceries 0/0/60.00, RTA 900.00.

**Notes**

Recaptured after the recorder restart (first run 04:15-04:16Z was unrecorded). 'Underfunded' button absent when no target; present with a target (see underfunded_category). One POST /api/v1/catalog (200) in the window. The last window also contained two background sync POSTs.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Quick-assign Average Assigned

Fixture: [`quick_assign/average_assigned.json`](quick_assign/average_assigned.json) · operation `quick_assign` · captured 2026-12-14

**Starting state**

Jan 2027: Groceries 0/0/60.00 (Dec: assigned 100.00, one 40.00 AUD Grocer spend on AUD Checking), RTA 900.00; category inspector Auto-Assign section open

**UI steps**

1. select Groceries
2. click 'Average Assigned' button in inspector Auto-Assign

**Observed result**

Assigned 100.00 (button label 100.00), RTA 900 -> 800. Reset to 0 afterwards (outside window).

**After reload**

Not reloaded; the reset returned to Groceries 0/0/60.00, RTA 900.00.

**Notes**

Recaptured after the recorder restart (first run 04:15-04:16Z was unrecorded). 'Underfunded' button absent when no target; present with a target (see underfunded_category). One POST /api/v1/catalog (200) in the window. The last window also contained two background sync POSTs.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Quick-assign Average Spent

Fixture: [`quick_assign/average_spent.json`](quick_assign/average_spent.json) · operation `quick_assign` · captured 2026-12-14

**Starting state**

Jan 2027: Groceries 0/0/60.00 (Dec: assigned 100.00, one 40.00 AUD Grocer spend on AUD Checking), RTA 900.00; category inspector Auto-Assign section open

**UI steps**

1. select Groceries
2. click 'Average Spent' button in inspector Auto-Assign

**Observed result**

Assigned 40.00 (button label 40.00), RTA 900 -> 860. Reset to 0 afterwards (outside window).

**After reload**

Not reloaded; the reset returned to Groceries 0/0/60.00, RTA 900.00.

**Notes**

Recaptured after the recorder restart (first run 04:15-04:16Z was unrecorded). 'Underfunded' button absent when no target; present with a target (see underfunded_category). One POST /api/v1/catalog (200) in the window. The last window also contained two background sync POSTs.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Quick-assign Reset Assigned Amount

Fixture: [`quick_assign/reset_assigned_amount.json`](quick_assign/reset_assigned_amount.json) · operation `quick_assign` · captured 2026-12-14

**Starting state**

Jan Groceries assigned 25.00 (typed), available 85.00, RTA 875.00

**UI steps**

1. select Groceries
2. click 'Reset Assigned Amount'

**Observed result**

Assigned 0.00, available 60.00, RTA 900.00.

**After reload**

no reload

**Notes**

AUTO-RESET-01 related. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Quick-assign Reset Available Amount

Fixture: [`quick_assign/reset_available_amount.json`](quick_assign/reset_available_amount.json) · operation `quick_assign` · captured 2026-12-14

**Starting state**

Jan Groceries 0/0/60.00, RTA 900.00

**UI steps**

1. select Groceries
2. click 'Reset Available Amount'

**Observed result**

Assigned -60.00, available 0.00, RTA 960.00 (carried-over money returned to RTA).

**After reload**

Undo/Redo checked; no reload.

**Notes**

AUTO-RESET-01-like (carry-over variant; not the +10 activity vector). One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Quick-assign Spent Last Month

Fixture: [`quick_assign/spent_last_month.json`](quick_assign/spent_last_month.json) · operation `quick_assign` · captured 2026-12-14

**Starting state**

Jan 2027: Groceries 0/0/60.00 (Dec: assigned 100.00, one 40.00 AUD Grocer spend on AUD Checking), RTA 900.00; category inspector Auto-Assign section open

**UI steps**

1. select Groceries
2. click 'Spent Last Month' button in inspector Auto-Assign

**Observed result**

Assigned 40.00, available 100.00, RTA 900 -> 860. Reset to 0 afterwards (outside window).

**After reload**

Not reloaded; the reset returned to Groceries 0/0/60.00, RTA 900.00.

**Notes**

Recaptured after the recorder restart (first run 04:15-04:16Z was unrecorded). 'Underfunded' button absent when no target; present with a target (see underfunded_category). One POST /api/v1/catalog (200) in the window. The last window also contained two background sync POSTs.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Quick-assign Underfunded on a monthly 200 target

Fixture: [`quick_assign/underfunded_category.json`](quick_assign/underfunded_category.json) · operation `quick_assign` · captured 2026-12-14

**Starting state**

Dec Vacation target monthly 200 'Set aside another', assigned 0, RTA 1,000.00

**UI steps**

1. select Vacation
2. click 'Underfunded $200.00' in inspector

**Observed result**

Vacation assigned 200.00, row shows 'Funded'; RTA 800.00.

**After reload**

no reload (reset afterwards)

**Notes**

TARGET-01/07. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Open the Recent Moves panel

Fixture: [`recent_moves/open.json`](recent_moves/open.json) · operation `recent_moves` · captured 2026-12-14

**Starting state**

Panel closed; Undo/Redo disabled

**UI steps**

1. click Recent Moves

**Observed result**

Panel opened over the grid with tabs All / Moved / Assigned and an actor filter select (Everyone plus the plan's user names), grouped under a date heading ('14 Dec 2026 / Today'). Entries read '<actor> removed/assigned/moved $X from/to <category> <MON YYYY>'; deleted categories are labelled 'deleted category'. Entries from this session at that point: 'removed 60.00 from Groceries', 'removed 40.00 from Groceries', 'assigned 100.00 to Groceries' (newest first), then older ones from earlier batches.

**After reload**

Undo/Redo toolbar buttons were disabled after reload (undo stack is session-only); history list persisted.

**Notes**

MONEY-03 (T/O): exact tab predicates stay unverified. No first-party request recorded in the window (observation only). Individual entries could not be undone from the panel (entries are plain buttons that jump to the category).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Recent Moves: All tab

Fixture: [`recent_moves/tab_all.json`](recent_moves/tab_all.json) · operation `recent_moves` · captured 2026-12-14

**Starting state**

Panel closed; Undo/Redo disabled

**UI steps**

1. click tab All

**Observed result**

All tab listed 38 entries (the union).

**After reload**

Undo/Redo toolbar buttons were disabled after reload (undo stack is session-only); history list persisted.

**Notes**

MONEY-03 (T/O): exact tab predicates stay unverified. No first-party request recorded in the window (observation only). Individual entries could not be undone from the panel (entries are plain buttons that jump to the category).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Recent Moves: Assigned tab

Fixture: [`recent_moves/tab_assigned.json`](recent_moves/tab_assigned.json) · operation `recent_moves` · captured 2026-12-14

**Starting state**

Panel closed; Undo/Redo disabled

**UI steps**

1. click tab Assigned

**Observed result**

Assigned tab listed 32 entries (assigned and removed lines); no 'moved' lines.

**After reload**

Undo/Redo toolbar buttons were disabled after reload (undo stack is session-only); history list persisted.

**Notes**

MONEY-03 (T/O): exact tab predicates stay unverified. No first-party request recorded in the window (observation only). Individual entries could not be undone from the panel (entries are plain buttons that jump to the category).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Recent Moves: Moved tab

Fixture: [`recent_moves/tab_moved.json`](recent_moves/tab_moved.json) · operation `recent_moves` · captured 2026-12-14

**Starting state**

Panel closed; Undo/Redo disabled

**UI steps**

1. click tab Moved

**Observed result**

Moved tab listed 6 entries (moves between categories and removals from deleted categories); none of the Groceries assign/remove entries.

**After reload**

Undo/Redo toolbar buttons were disabled after reload (undo stack is session-only); history list persisted.

**Notes**

MONEY-03 (T/O): exact tab predicates stay unverified. No first-party request recorded in the window (observation only). Individual entries could not be undone from the panel (entries are plain buttons that jump to the category).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Redo cover overspending

Fixture: [`undo/redo_cover_overspending.json`](undo/redo_cover_overspending.json) · operation `undo` · captured 2026-12-14

**Starting state**

post-undo

**UI steps**

1. click Redo

**Observed result**

Groceries 80, Dining 20/-20/0 again.

**After reload**

Reload kept it.

**Notes**

One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Redo Move Money

Fixture: [`undo/redo_move_money.json`](undo/redo_move_money.json) · operation `undo` · captured 2026-12-14

**Starting state**

Groceries 100, Dining 0

**UI steps**

1. click Redo

**Observed result**

Groceries 70, Dining 30 again.

**After reload**

Reload kept moved state.

**Notes**

MONEY-04 undo/redo/reload pattern. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Toolbar Redo after that Undo

Fixture: [`undo/redo_reset_available.json`](undo/redo_reset_available.json) · operation `undo` · captured 2026-12-14

**Starting state**

as after undo

**UI steps**

1. click Redo

**Observed result**

Reapplied: assigned -60.00, available 0, RTA 960.00.

**After reload**

n/a

**Notes**

One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Undo cover overspending

Fixture: [`undo/undo_cover_overspending.json`](undo/undo_cover_overspending.json) · operation `undo` · captured 2026-12-14

**Starting state**

post-cover

**UI steps**

1. click Undo

**Observed result**

Groceries 100, Dining available -20 (overspent) again.

**After reload**

n/a

**Notes**

One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Undo deletion of Custom target

Fixture: [`undo/undo_delete_custom_target.json`](undo/undo_delete_custom_target.json) · operation `undo` · captured 2026-12-14

**Starting state**

deleted

**UI steps**

1. click Undo

**Observed result**

Custom Have a Balance 200 restored.

**After reload**

n/a

**Notes**

TARGET-04 (T). One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: be_monthly_subcategory_budget_calculations |

## Undo target delete

Fixture: [`undo/undo_delete_target.json`](undo/undo_delete_target.json) · operation `undo` · captured 2026-12-14

**Starting state**

target deleted

**UI steps**

1. click Undo

**Observed result**

Target restored with $100.00/week.

**After reload**

n/a

**Notes**

TARGET-04 (Undo restores). One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: be_monthly_subcategory_budget_calculations |

## Undo Move Money

Fixture: [`undo/undo_move_money.json`](undo/undo_move_money.json) · operation `undo` · captured 2026-12-14

**Starting state**

Groceries 70, Dining 30

**UI steps**

1. click Undo

**Observed result**

Groceries 100, Dining 0.

**After reload**

n/a

**Notes**

One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Toolbar Undo after Reset Available Amount

Fixture: [`undo/undo_reset_available.json`](undo/undo_reset_available.json) · operation `undo` · captured 2026-12-14

**Starting state**

Jan Groceries assigned -60.00, available 0, RTA 960.00

**UI steps**

1. click Undo

**Observed result**

Back to assigned 0, available 60.00, RTA 900.00. Redo became enabled.

**After reload**

n/a

**Notes**

MONEY-04-style undo. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
