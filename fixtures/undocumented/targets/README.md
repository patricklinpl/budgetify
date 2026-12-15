# Targets

Source: `ynab_web_undocumented`. Redacted observations of the YNAB web app made with ordinary UI actions on a synthetic test plan. They describe what was observed; they are not an API contract and are not for replaying private calls.

## Custom target Have a balance of 200, no date

Fixture: [`create_target/custom_have_balance_200_no_date.json`](create_target/custom_have_balance_200_no_date.json) · operation `create_target` · captured 2026-12-14

**Starting state**

Dec 2026 (today 14th), Vacation no target, assigned 0, RTA 1,000.00

**UI steps**

1. Create Target
2. Custom
3. I want to > Have a balance of
4. amount 200
5. Save Target

**Observed result**

'Have a Balance of $200.00 Eventually', 0%, Balance Needed 200, Current 0, To Go 200; row '$200.00 needed eventually'. Custom editor options: Set aside / Fill up to / Have a balance of, Due by date checkbox (and Repeat for Set aside/Fill up to).

**After reload**

n/a

**Notes**

TARGET-04/06. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: be_monthly_subcategory_budget_calculations |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: be_monthly_subcategory_budget_calculations |

## Monthly target 200 Refill up to (first)

Fixture: [`create_target/monthly_200_refill_up_to.json`](create_target/monthly_200_refill_up_to.json) · operation `create_target` · captured 2026-12-14

**Starting state**

Dec 2026 (today 14th), Vacation no target, assigned 0, RTA 1,000.00

**UI steps**

1. Create Target
2. Monthly
3. amount 200
4. I want to > Refill up to
5. Save Target

**Observed result**

'Refill Up to $200.00 Each Month By the End of the Month', 'Assign Needed This Month $200.00', Funded 0, To Go 200; row '$200.00 needed by the 31st'.

**After reload**

n/a

**Notes**

TARGET-05/06. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: be_monthly_subcategory_budget_calculations |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Recreate Refill 200 target for the verified Jan view

Fixture: [`create_target/monthly_200_refill_up_to_second.json`](create_target/monthly_200_refill_up_to_second.json) · operation `create_target` · captured 2026-12-14

**Starting state**

Dec 2026 (today 14th), Vacation no target, assigned 0, RTA 1,000.00

**UI steps**

1. Create Target
2. Monthly
3. Refill up to
4. 200
5. Save

**Observed result**

As the first Refill creation.

**After reload**

n/a

**Notes**

Setup for the next window. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: be_monthly_subcategory_budget_calculations |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Monthly target 200 set aside another

Fixture: [`create_target/monthly_200_set_aside_another.json`](create_target/monthly_200_set_aside_another.json) · operation `create_target` · captured 2026-12-14

**Starting state**

Dec 2026 (today 14th), Vacation no target, assigned 0, RTA 1,000.00

**UI steps**

1. Create Target
2. Monthly
3. amount 200
4. Save Target

**Observed result**

'Set Aside Another $200.00 Each Month By the End of the Month', 'Assign $200.00 to meet your target', row '$200.00 more needed by the 31st'. Editor: day-of-month select (Last Day ... 1st) and 'I want to' options Set aside another / Refill up to.

**After reload**

n/a

**Notes**

TARGET-06. Two windows share this name; the first (05:22:36) did not save (selector miss). One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: be_monthly_subcategory_budget_calculations |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Weekly target 200 (default day Saturday)

Fixture: [`create_target/weekly_saturday_200.json`](create_target/weekly_saturday_200.json) · operation `create_target` · captured 2026-12-14

**Starting state**

Dec 2026 (today 14th), Vacation no target, assigned 0, RTA 1,000.00

**UI steps**

1. select Vacation
2. Create Target
3. tab Weekly
4. amount 200
5. Save Target

**Observed result**

Inspector: 'Set Aside Another $200.00 Each Week By Saturday', 0%, 'Assign $400.00 to meet your target'; grid row '$400.00 more needed this month'; Jan shows $1,000.00 needed (five Saturdays). Editor options: day-of-week select, 'Next month' and 'I want to: Set aside another'.

**After reload**

Persisted after later reload (checked when amount edited).

**Notes**

TARGET-03/06. Dec needed 400 here (two remaining Saturdays from the 14th), not the 800 in the issue. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: be_monthly_subcategory_budget_calculations |

## Yearly target 200 (date ended Feb 5 2027)

Fixture: [`create_target/yearly_200_due_2027_01_01.json`](create_target/yearly_200_due_2027_01_01.json) · operation `create_target` · captured 2026-12-14

**Starting state**

Dec 2026 (today 14th), Vacation no target, assigned 0, RTA 1,000.00

**UI steps**

1. Create Target
2. Yearly
3. amount 200
4. Tab (calendar opens, a click moved date)
5. Save Target

**Observed result**

Inspector 'Set Aside Another $200.00 Each Year By Feb 5 2027', 'Assign $66.67 this month to stay on track', To Go 200.00 (200/3 months).

**After reload**

n/a

**Notes**

TARGET-04 variant: the saved date was Feb 5 2027, not Jan 1 (calendar popup). Default date field is 01/01/2027. Several POSTs (4) in window (extra background syncs).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: be_monthly_subcategory_budget_calculations |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |

## Delete the Custom target

Fixture: [`delete_target/custom_delete.json`](delete_target/custom_delete.json) · operation `delete_target` · captured 2026-12-14

**Starting state**

Custom have-balance 200

**UI steps**

1. Edit Target
2. Delete

**Observed result**

Deleted without confirmation.

**After reload**

n/a

**Notes**

TARGET-04. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: be_monthly_subcategory_budget_calculations |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: be_monthly_subcategory_budget_calculations |

## Delete target (editor Delete button)

Fixture: [`delete_target/delete.json`](delete_target/delete.json) · operation `delete_target` · captured 2026-12-14

**Starting state**

Weekly 100

**UI steps**

1. Edit Target
2. Delete

**Observed result**

Target removed at once, no confirmation; inspector shows 'Create Target'; grid indicator gone.

**After reload**

n/a

**Notes**

TARGET-04. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: be_monthly_subcategory_budget_calculations |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: be_monthly_subcategory_budget_calculations |

## Edit target amount, then Cancel

Fixture: [`edit_target/cancel.json`](edit_target/cancel.json) · operation `edit_target` · captured 2026-12-14

**Starting state**

Weekly 200

**UI steps**

1. Edit Target
2. type 300
3. Cancel

**Observed result**

Unchanged: $200.00 each week.

**After reload**

n/a

**Notes**

TARGET-03 undo/cancel family. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Edit weekly amount 200 -> 100

Fixture: [`edit_target/change_amount_to_100.json`](edit_target/change_amount_to_100.json) · operation `edit_target` · captured 2026-12-14

**Starting state**

Weekly 200

**UI steps**

1. Edit Target
2. amount 100
3. Save Target

**Observed result**

Inspector 'Set Aside Another $100.00 Each Week By Saturday' but To Go still $400.00 and grid '$400.00 more needed'.

**After reload**

After reload identical.

**Notes**

TARGET-03. Dec needs 400 for 100/week (4 Saturdays x 100) but needed 400 for 200/week at creation (2 remaining) - formula unverified. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: be_monthly_subcategory_budget_calculations |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: be_monthly_subcategory_budget_calculations |

## Switch to Fill up to 200 due 31/12/2026

Fixture: [`edit_target/custom_fill_up_to_200_due_2026_12_31.json`](edit_target/custom_fill_up_to_200_due_2026_12_31.json) · operation `edit_target` · captured 2026-12-14

**Starting state**

have-balance 200, assigned 56.79, spent 10

**UI steps**

1. Edit Target
2. I want to > Fill up to
3. date field 31/12/2026
4. Tab
5. Save Target

**Observed result**

'Fill Up to $200.00 By Dec 31 2026', 28%, 'Assign $143.21 more this month', Funded 56.79, To Go 143.21; row '$143.21 more needed by December 31st'.

**After reload**

After reload identical (available 46.79).

**Notes**

TARGET-MODE-01 (28%, 56.79 funded, 143.21 to go match). One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: be_monthly_subcategory_budget_calculations |

## Add Repeat every 2 months

Fixture: [`edit_target/custom_repeat_interval_2.json`](edit_target/custom_repeat_interval_2.json) · operation `edit_target` · captured 2026-12-14

**Starting state**

Fill up to 200 due Dec 31

**UI steps**

1. Edit Target
2. tick Repeat
3. set interval 2 (select + arrow key)
4. Save Target

**Observed result**

Inspector 'Refill Up to $200.00 Every 2 Months By Dec 31 2026' (title wording changes to Refill when repeating), 28%, To Go 143.21.

**After reload**

After reload still 'Every 2 Months'.

**Notes**

TARGET-DATED-01 (T). Unit-of-time select left at default. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: be_monthly_subcategory_budget_calculations |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Switch repeating target back to Have a balance

Fixture: [`edit_target/custom_switch_to_have_balance.json`](edit_target/custom_switch_to_have_balance.json) · operation `edit_target` · captured 2026-12-14

**Starting state**

Fill up 200 every 2 months

**UI steps**

1. Edit Target
2. I want to > Have a balance of
3. Save Target

**Observed result**

'Have a Balance of $200.00 Eventually' 23% Current 46.79 To Go 153.21. The Repeat/date controls disappear; switching to Fill up to again shows the date reset to 01/01/2027 with Repeat unticked (2-month repeat not restored).

**After reload**

n/a

**Notes**

TARGET-MODE-01 (T). One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: be_monthly_subcategory_budget_calculations |

## Assign 125 to a Monthly 200 target

Fixture: [`fund_target/assign_125_of_200_monthly.json`](fund_target/assign_125_of_200_monthly.json) · operation `fund_target` · captured 2026-12-14

**Starting state**

Monthly 200 set aside, assigned 0

**UI steps**

1. type 125, Enter

**Observed result**

62%, 'Assign $75.00 more to meet your target', To Go 75.00, row '$75.00 more needed by the 31st'; RTA 875.00.

**After reload**

n/a

**Notes**

TARGET-01 (T): remaining 75 as in the issue. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Assign the remaining 75 (assigned 200)

Fixture: [`fund_target/assign_remaining_75_fully_funded.json`](fund_target/assign_remaining_75_fully_funded.json) · operation `fund_target` · captured 2026-12-14

**Starting state**

assigned 125

**UI steps**

1. type 200, Enter

**Observed result**

Inspector 'You've met your target!', To Go 0.00; row 'Funded'; RTA 800.00.

**After reload**

n/a

**Notes**

TARGET-01. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Refill target: assign 100

Fixture: [`fund_target/refill_assign_100_of_200.json`](fund_target/refill_assign_100_of_200.json) · operation `fund_target` · captured 2026-12-14

**Starting state**

Refill 200, assigned 0

**UI steps**

1. type 100, Enter

**Observed result**

50%, 'Assign $100.00 more', Funded 100, To Go 100, available 100.

**After reload**

n/a

**Notes**

TARGET-05 (T). One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Snooze the weekly target for this month

Fixture: [`snooze_target/this_month.json`](snooze_target/this_month.json) · operation `snooze_target` · captured 2026-12-14

**Starting state**

Weekly 200 target, needs 400

**UI steps**

1. tick 'Snooze target for this month'

**Observed result**

Grid indicator disappeared (Vacation $0.00); in Jan the target stayed active ($1,000.00 needed) and the snooze checkbox was disabled (future month).

**After reload**

n/a

**Notes**

TARGET-02 (future-month snooze disabled; reactivation next month T). One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_monthly_subcategory_budgets; response: none |

## Un-snooze (second window is the real one)

Fixture: [`snooze_target/unsnooze_this_month.json`](snooze_target/unsnooze_this_month.json) · operation `snooze_target` · captured 2026-12-14

**Starting state**

snoozed

**UI steps**

1. untick 'Snooze target for this month'

**Observed result**

Indicator back: '$400.00 more needed this month'.

**After reload**

n/a

**Notes**

TARGET-02. Two windows share this name: the first (05:18:22-25) clicked nothing (selector miss, no request); the second (05:18:30-34) did the un-snooze. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_monthly_subcategory_budgets; response: none |

## Save a monthly target with an empty amount

Fixture: [`validation/empty_amount.json`](validation/empty_amount.json) · operation `validation` · captured 2026-12-14

**Starting state**

Monthly editor open

**UI steps**

1. Create Target
2. Monthly
3. amount (cleared)
4. Save Target

**Observed result**

Inline message 'Targets require a positive amount.'; editor stayed open; no target created.

**After reload**

n/a

**Notes**

Validation. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Custom Set aside 50 with past due date 01/01/2020

Fixture: [`validation/past_due_date.json`](validation/past_due_date.json) · operation `validation` · captured 2026-12-14

**Starting state**

Custom editor, default Set aside

**UI steps**

1. amount 50
2. date 01/01/2020
3. Save Target

**Observed result**

Saved without error: 'Set Aside Another $50.00 By Jan 1 2020', To Go 0.00 (assigned 56.79).

**After reload**

n/a

**Notes**

Past date accepted. drive.py refused to re-pick the 'Set aside' option (its description contains 'subscriptions' and trips the forbidden regex); default option was already Set aside. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: be_monthly_subcategory_budget_calculations |

## Save a monthly target with amount 0

Fixture: [`validation/zero_amount.json`](validation/zero_amount.json) · operation `validation` · captured 2026-12-14

**Starting state**

Monthly editor open

**UI steps**

1. Create Target
2. Monthly
3. amount 0
4. Save Target

**Observed result**

Inline message 'Targets require a positive amount.'; editor stayed open; no target created.

**After reload**

n/a

**Notes**

Validation. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Repeating dated target viewed in Jan

Fixture: [`view_target/custom_dated_future_month.json`](view_target/custom_dated_future_month.json) · operation `view_target` · captured 2026-12-14

**Starting state**

as above

**UI steps**

1. click next month

**Observed result**

Jan: 'Refill Up to $200.00 Every 2 Months By Feb 28 2027', 0%, 'Assign $100.00 this month', To Go 200.00; Jan row available read 0.00 (unverified).

**After reload**

n/a

**Notes**

TARGET-DATED-01 preview: due date rolls to Feb 28 2027. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Have a balance 200 with assigned 56.79 and 10.00 spend

Fixture: [`view_target/have_balance_assigned_56_79_spent_10.json`](view_target/have_balance_assigned_56_79_spent_10.json) · operation `view_target` · captured 2026-12-14

**Starting state**

Assigned 56.79, 10.00 AUD Grocer spend on Vacation

**UI steps**

1. select Vacation

**Observed result**

23%, 'If you assign $56.79 each month, you will meet your target in 3 months', Current Balance 46.79, To Go 153.21; row '$153.21 more needed eventually', activity -10.00, available 46.79.

**After reload**

n/a

**Notes**

TARGET-MODE-01 numbers match (46.79/153.21/23%). Setup: assigned 56.79 and 10.00 spend (outside window). RTA 943.21.

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Refill target 200 with Dec assigned 100, viewed in Jan

Fixture: [`view_target/refill_future_month_verified.json`](view_target/refill_future_month_verified.json) · operation `view_target` · captured 2026-12-14

**Starting state**

Dec assigned 100, available 100, 50% funded

**UI steps**

1. click next month budget

**Observed result**

Jan row: assigned 0.00, available 100.00 (carried); inspector 'Refill Up to $200.00', 0%, Assign Needed 200.00, Funded 0.00, To Go 200.00.

**After reload**

n/a

**Notes**

TARGET-05 (T): carried available shows but target-funded 0 / 200 to go, same as the issue. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Not captured or blocked

- **create_target / yearly_200_due_jan_2027** (uncaptured): Save blocked by open calendar popup; see yearly_200_due_2027_01_01
- **fund_target / assign_125_of_200** (uncaptured): no target present
- **view_target / refill_future_month** (uncaptured): row read unreliable; verified in the second window
