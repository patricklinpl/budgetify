# Scheduled transactions

Source: `ynab_web_undocumented`. Redacted observations of the YNAB web app made with ordinary UI actions on a synthetic test plan. They describe what was observed; they are not an API contract and are not for replaying private calls.

## Turn a future-dated row into a Daily schedule via the date picker's Repeat select

Fixture: [`create/daily_via_edit.json`](create/daily_via_edit.json) · operation `create` · captured 2026-12-15

**Starting state**

Register had a future row 20/12/2026 AUD Store 10.00 memo 'AUD Sched daily', Repeat Never (it was saved by an accidental Enter in the payee field; the Repeat select sits at the bottom of the date picker)

**UI steps**

1. select the row, Enter to edit
2. focus the Repeat select in the date picker
3. ArrowDown once, Enter
4. Save

**Observed result**

Row now shows a repeat icon next to 20/12/2026 and the selection toolbar offers 'Enter Now' (not shown for plain rows). Working Balance unchanged 1,010.00 (future rows are not counted). Exact selected value is inferred as Daily (first option after Never); the label was not read back.

**After reload**

not checked yet

**Notes**

SCHED-01 style. Setup was via edit not create: a one-step creation did not apply because Enter in the payee field saved with Never. Repeat options (from the select's markup): Never, Daily, Weekly, EveryOtherWeek, TwiceAMonth, Every 4 weeks, Monthly and further options (list truncated in my read).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups; response: be_monthly_subcategory_budget_calculations |

## Create monthly schedule starting on the 30th

Fixture: [`create/monthly_30.json`](create/monthly_30.json) · operation `create` · captured 2026-12-15

**Starting state**

AUD Checking with monthly-31 schedule and its posted rows

**UI steps**

1. Add Transaction
2. date 30/01/2027
3. payee AUD Store
4. category Vacation (from list)
5. memo AUD sched monthly 30
6. outflow 10.00
7. Repeat select = Monthly (read back Monthly)
8. Save

**Observed result**

Scheduled row 30/01/2027 AUD Store Vacation 10.00 appeared under Scheduled Transactions.

**After reload**

not reloaded

**Notes**

SCHED-03. A first save attempt with a wrong payee/memo (typing glitch in my helper) was deleted before this capture; its window is outside BEGIN/END of this slug (the BEGIN here was written after the redo).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups; response: be_monthly_subcategory_budget_calculations |

## Create monthly schedule starting on the 31st

Fixture: [`create/monthly_31.json`](create/monthly_31.json) · operation `create` · captured 2026-12-15

**Starting state**

AUD Checking, no schedules, RTA 1,000.00, balance 1,000.00

**UI steps**

1. Add Transaction
2. date 31/01/2027
3. payee AUD Store (picked from list)
4. category Vacation (picked from list, not Create)
5. memo AUD sched monthly 31
6. outflow 10.00
7. clicked date field, select Repeat = Monthly (read back: Monthly)
8. Save

**Observed result**

A row appeared under 'Scheduled Transactions' dated 31/01/2027, AUD Store, Wants: Vacation, 10.00, 'Repeats monthly'. Balance not changed.

**After reload**

not reloaded yet at this step (checked at end)

**Notes**

SCHED-03. Date filled with fill+Tab, Repeat set with select and read back before Save.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups; response: be_monthly_subcategory_budget_calculations |

## Scheduled split transaction

Fixture: [`create/scheduled_split.json`](create/scheduled_split.json) · operation `create` · captured 2026-12-15

**Starting state**

AUD Checking with other schedules

**UI steps**

1. Add Transaction
2. date 01/01/2027
3. payee AUD Store
4. outflow 30.00
5. category field: Split (Multiple Categories)
6. line 1 Groceries 20.00
7. line 2 Vacation 10.00
8. Repeat select = Monthly (read back)
9. Save

**Observed result**

Scheduled row 01/01/2027 'Split (Multiple Categories)...' 30.00 with lines Needs: Groceries 20.00 and Wants: Vacation 10.00, 'Repeats monthly'.

**After reload**

not reloaded

**Notes**

SCHED-04. Splits carry over to the scheduled row.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups; response: be_monthly_subcategory_budget_calculations |

## Scheduled transfer from AUD Checking to AUD Visa

Fixture: [`create/scheduled_transfer.json`](create/scheduled_transfer.json) · operation `create` · captured 2026-12-15

**Starting state**

AUD Checking; schedules exist from earlier steps

**UI steps**

1. Add Transaction on AUD Checking
2. date 01/01/2027
3. payee 'Transfer : AUD Visa' picked from list (category auto-filled 'Credit Card Payments: AUD Visa')
4. memo AUD sched transfer
5. outflow 10.00
6. Repeat select = Monthly (read back)
7. Save

**Observed result**

Scheduled row 01/01/2027 payee shown as 'Payment: AUD Visa', category 'Credit Card Payments: AUD Visa', 10.00 outflow, under Scheduled Transactions.

**After reload**

not reloaded

**Notes**

SCHED-04. Because the target is a credit card, the transfer is a card payment (category Credit Card Payments: AUD Visa), not a plain budget transfer.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups; response: be_monthly_subcategory_budget_calculations, be_payees |

## Create Twice a month schedule starting 31 January

Fixture: [`create/twice_a_month_31.json`](create/twice_a_month_31.json) · operation `create` · captured 2026-12-15

**Starting state**

AUD Checking with other test schedules

**UI steps**

1. Add Transaction
2. date 31/01/2027
3. payee AUD Store
4. category Vacation
5. memo AUD sched twice 31
6. outflow 10.00
7. Repeat select = Twice a month (read back)
8. Save

**Observed result**

Scheduled row 31/01/2027 AUD Store Vacation 10.00 appeared.

**After reload**

not reloaded

**Notes**

SCHED-03.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups; response: be_monthly_subcategory_budget_calculations |

## Create yearly schedule on 29 February 2028

Fixture: [`create/yearly_29_feb.json`](create/yearly_29_feb.json) · operation `create` · captured 2026-12-15

**Starting state**

AUD Checking with the monthly schedules

**UI steps**

1. Add Transaction
2. date 29/02/2028
3. payee AUD Store
4. category Vacation
5. memo AUD sched yearly 29feb
6. outflow 10.00
7. Repeat select = Yearly (read back Yearly)
8. Save

**Observed result**

Scheduled row 29/02/2028 AUD Store Vacation 10.00 appeared; the date field accepted the leap day.

**After reload**

not reloaded

**Notes**

SCHED-03.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups; response: none |

## Delete a schedule and Undo

Fixture: [`delete/delete_and_undo.json`](delete/delete_and_undo.json) · operation `delete` · captured 2026-12-15

**Starting state**

Top schedule 'AUD Sched daily' next date 23/06/2031 plus another schedule 21/12/2026

**UI steps**

1. select the schedule row
2. toolbar More: the menu offered Duplicate, Memo..., Move to Account, Delete (no Skip entry)
3. Delete
4. Undo

**Observed result**

Delete removed the schedule row at once without confirmation. Undo restored it with date 23/06/2031 and memo 'AUD Sched daily'. Balance effect none (future rows not counted).

**After reload**

not checked

**Notes**

SCHED-02. Skip / skip next occurrence is NOT offered in the More menu (uncaptured via UI: no control found).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups; response: none |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups; response: none |

## Edit a scheduled transaction: amount and date

Fixture: [`edit/amount_and_date.json`](edit/amount_and_date.json) · operation `edit` · captured 2026-12-15

**Starting state**

Scheduled row 30/04/2027 AUD Store Vacation 10.00 (monthly, after three Enter Nows)

**UI steps**

1. Ticked the row, Enter to open the editor
2. date filled 15/05/2027 + Tab
3. outflow filled 25.00
4. Save

**Observed result**

Row now shows 15/05/2027 and 25.00 under Scheduled Transactions; posted rows unchanged.

**After reload**

reload done later in the run; row not re-read specifically

**Notes**

SCHED-01/02 style edit. Whether Repeat stayed Monthly after the edit was not read back.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups; response: none |

## Enter Now on a Daily schedule

Fixture: [`enter_now/daily.json`](enter_now/daily.json) · operation `enter_now` · captured 2026-12-15

**Starting state**

Daily schedule 20/12/2026 AUD Store 10.00 Vacation memo 'AUD Sched daily'; Working 1,010.00; app today 14/12/2026

**UI steps**

1. select the schedule row
2. toolbar 'Enter Now'

**Observed result**

A real transaction dated 14/12/2026 (today, not the scheduled date) AUD Store 10.00 appeared; the schedule advanced from 20/12/2026 to 21/12/2026 (+1 day). Working 1,010.00 to 1,000.00.

**After reload**

not checked yet

**Notes**

SCHED-01 (Enter Now creates one outflow and advances the retained schedule). Entered date was today, matching the reference text 'Nov23 outflow' pattern.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Change Repeat to 'Every 4 weeks' then Enter Now

Fixture: [`enter_now/every_4_weeks.json`](enter_now/every_4_weeks.json) · operation `enter_now` · captured 2026-12-15

**Starting state**

Retained schedule 'AUD Sched daily' AUD Store 10.00 Vacation, next date 26/01/2027; app today 14/12/2026

**UI steps**

1. select the schedule row, Enter to edit
2. focus Repeat select in the date picker, ArrowDown once, Enter
3. Save
4. toolbar Enter Now

**Observed result**

After the edit and Enter Now the schedule's next date went 26/01/2027 to 23/02/2027. Each Enter Now also posted a 10.00 transaction dated today 14/12/2026. Edit and Enter Now are in one BEGIN/END window.

**After reload**

not checked

**Notes**

SCHED-03 (client helper vectors) comparison: the date delta is a result of the label I inferred by ArrowDown count; the label text was not read back (unverified). Chain is cumulative, each step starts from the previous result, so the starting dates are not the vectors in the issue table. Edit-frequency and Enter Now cannot be separated in time.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups; response: none |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Change Repeat to 'Every other week' then Enter Now

Fixture: [`enter_now/every_other_week.json`](enter_now/every_other_week.json) · operation `enter_now` · captured 2026-12-15

**Starting state**

Retained schedule 'AUD Sched daily' AUD Store 10.00 Vacation, next date 28/12/2026; app today 14/12/2026

**UI steps**

1. select the schedule row, Enter to edit
2. focus Repeat select in the date picker, ArrowDown once, Enter
3. Save
4. toolbar Enter Now

**Observed result**

After the edit and Enter Now the schedule's next date went 28/12/2026 to 11/01/2027. Each Enter Now also posted a 10.00 transaction dated today 14/12/2026. Edit and Enter Now are in one BEGIN/END window.

**After reload**

not checked

**Notes**

SCHED-03 (client helper vectors) comparison: the date delta is a result of the label I inferred by ArrowDown count; the label text was not read back (unverified). Chain is cumulative, each step starts from the previous result, so the starting dates are not the vectors in the issue table. Edit-frequency and Enter Now cannot be separated in time.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups; response: be_monthly_subcategory_budget_calculations |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Change Repeat to 'Monthly' then Enter Now

Fixture: [`enter_now/monthly.json`](enter_now/monthly.json) · operation `enter_now` · captured 2026-12-15

**Starting state**

Retained schedule 'AUD Sched daily' AUD Store 10.00 Vacation, next date 23/02/2027; app today 14/12/2026

**UI steps**

1. select the schedule row, Enter to edit
2. focus Repeat select in the date picker, ArrowDown once, Enter
3. Save
4. toolbar Enter Now

**Observed result**

After the edit and Enter Now the schedule's next date went 23/02/2027 to 23/03/2027. Each Enter Now also posted a 10.00 transaction dated today 14/12/2026. Edit and Enter Now are in one BEGIN/END window.

**After reload**

not checked

**Notes**

SCHED-03 (client helper vectors) comparison: the date delta is a result of the label I inferred by ArrowDown count; the label text was not read back (unverified). Chain is cumulative, each step starts from the previous result, so the starting dates are not the vectors in the issue table. Edit-frequency and Enter Now cannot be separated in time.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups; response: none |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Enter Now on monthly schedule dated 30/01/2027

Fixture: [`enter_now/monthly_30_first.json`](enter_now/monthly_30_first.json) · operation `enter_now` · captured 2026-12-15

**Starting state**

Scheduled row 30/01/2027 AUD Store 10.00 Monthly

**UI steps**

1. Ticked only that scheduled row, clicked Enter Now

**Observed result**

Posted row AUD Store 10.00 dated 15/12/2026 (today); the schedule moved 30/01/2027 -> 28/02/2027 (February clamp).

**After reload**

not reloaded

**Notes**

SCHED-03.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |

## Enter Now on monthly schedule dated 31/01/2027

Fixture: [`enter_now/monthly_31_first.json`](enter_now/monthly_31_first.json) · operation `enter_now` · captured 2026-12-15

**Starting state**

Scheduled row 31/01/2027 AUD Store 10.00 Monthly

**UI steps**

1. Ticked scheduled row (checkrow), clicked Enter Now

**Observed result**

A posted row AUD Store 10.00 appeared dated 15/12/2026 (today, not the schedule date) and the schedule moved 31/01/2027 -> 28/02/2027.

**After reload**

not reloaded

**Notes**

SCHED-03. Posted date = today. Next date clamps to end of February.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |

## Second Enter Now on monthly 31st schedule

Fixture: [`enter_now/monthly_31_second.json`](enter_now/monthly_31_second.json) · operation `enter_now` · captured 2026-12-15

**Starting state**

Scheduled row 28/02/2027 (after first Enter Now)

**UI steps**

1. Ticked only the scheduled row, clicked Enter Now

**Observed result**

Schedule moved 28/02/2027 -> 31/03/2027: the anchor day 31 is remembered, not drifted to 28. Another posted row dated 15/12/2026 appeared.

**After reload**

not reloaded

**Notes**

SCHED-03. A first attempt left an earlier posted row ticked, which hides Enter Now; it produced no action and was redone.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Third Enter Now on monthly 31st schedule

Fixture: [`enter_now/monthly_31_third.json`](enter_now/monthly_31_third.json) · operation `enter_now` · captured 2026-12-15

**Starting state**

Scheduled row 31/03/2027

**UI steps**

1. Ticked only the scheduled row, clicked Enter Now

**Observed result**

Schedule moved 31/03/2027 -> 30/04/2027 (30-day month clamps, anchor 31 kept). Another posted row dated 15/12/2026.

**After reload**

not reloaded

**Notes**

SCHED-03. Sequence of next dates: 31/01 -> 28/02 -> 31/03 -> 30/04/2027.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Change Repeat to '10th option (+3 months)' then Enter Now

Fixture: [`enter_now/opt10.json`](enter_now/opt10.json) · operation `enter_now` · captured 2026-12-15

**Starting state**

Retained schedule 'AUD Sched daily' AUD Store 10.00 Vacation, next date 23/05/2027; app today 14/12/2026

**UI steps**

1. select the schedule row, Enter to edit
2. focus Repeat select in the date picker, ArrowDown once, Enter
3. Save
4. toolbar Enter Now

**Observed result**

After the edit and Enter Now the schedule's next date went 23/05/2027 to 23/08/2027. Each Enter Now also posted a 10.00 transaction dated today 14/12/2026. Edit and Enter Now are in one BEGIN/END window.

**After reload**

not checked

**Notes**

SCHED-03 (client helper vectors) comparison: the date delta is a result of the label I inferred by ArrowDown count; the label text was not read back (unverified). Chain is cumulative, each step starts from the previous result, so the starting dates are not the vectors in the issue table. Edit-frequency and Enter Now cannot be separated in time.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups; response: none |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Change Repeat to '11th option (+4 months)' then Enter Now

Fixture: [`enter_now/opt11.json`](enter_now/opt11.json) · operation `enter_now` · captured 2026-12-15

**Starting state**

Retained schedule 'AUD Sched daily' AUD Store 10.00 Vacation, next date 23/08/2027; app today 14/12/2026

**UI steps**

1. select the schedule row, Enter to edit
2. focus Repeat select in the date picker, ArrowDown once, Enter
3. Save
4. toolbar Enter Now

**Observed result**

After the edit and Enter Now the schedule's next date went 23/08/2027 to 23/12/2027. Each Enter Now also posted a 10.00 transaction dated today 14/12/2026. Edit and Enter Now are in one BEGIN/END window.

**After reload**

not checked

**Notes**

SCHED-03 (client helper vectors) comparison: the date delta is a result of the label I inferred by ArrowDown count; the label text was not read back (unverified). Chain is cumulative, each step starts from the previous result, so the starting dates are not the vectors in the issue table. Edit-frequency and Enter Now cannot be separated in time.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups; response: none |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Change Repeat to '12th option (+6 months, twice a year)' then Enter Now

Fixture: [`enter_now/opt12.json`](enter_now/opt12.json) · operation `enter_now` · captured 2026-12-15

**Starting state**

Retained schedule 'AUD Sched daily' AUD Store 10.00 Vacation, next date 23/12/2027; app today 14/12/2026

**UI steps**

1. select the schedule row, Enter to edit
2. focus Repeat select in the date picker, ArrowDown once, Enter
3. Save
4. toolbar Enter Now

**Observed result**

After the edit and Enter Now the schedule's next date went 23/12/2027 to 23/06/2028. Each Enter Now also posted a 10.00 transaction dated today 14/12/2026. Edit and Enter Now are in one BEGIN/END window.

**After reload**

not checked

**Notes**

SCHED-03 (client helper vectors) comparison: the date delta is a result of the label I inferred by ArrowDown count; the label text was not read back (unverified). Chain is cumulative, each step starts from the previous result, so the starting dates are not the vectors in the issue table. Edit-frequency and Enter Now cannot be separated in time.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups; response: none |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Change Repeat to '13th option (+1 year)' then Enter Now

Fixture: [`enter_now/opt13.json`](enter_now/opt13.json) · operation `enter_now` · captured 2026-12-15

**Starting state**

Retained schedule 'AUD Sched daily' AUD Store 10.00 Vacation, next date 23/06/2028; app today 14/12/2026

**UI steps**

1. select the schedule row, Enter to edit
2. focus Repeat select in the date picker, ArrowDown once, Enter
3. Save
4. toolbar Enter Now

**Observed result**

After the edit and Enter Now the schedule's next date went 23/06/2028 to 23/06/2029. Each Enter Now also posted a 10.00 transaction dated today 14/12/2026. Edit and Enter Now are in one BEGIN/END window.

**After reload**

not checked

**Notes**

SCHED-03 (client helper vectors) comparison: the date delta is a result of the label I inferred by ArrowDown count; the label text was not read back (unverified). Chain is cumulative, each step starts from the previous result, so the starting dates are not the vectors in the issue table. Edit-frequency and Enter Now cannot be separated in time.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups; response: none |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Change Repeat to '14th option (+2 years)' then Enter Now

Fixture: [`enter_now/opt14.json`](enter_now/opt14.json) · operation `enter_now` · captured 2026-12-15

**Starting state**

Retained schedule 'AUD Sched daily' AUD Store 10.00 Vacation, next date 23/06/2029; app today 14/12/2026

**UI steps**

1. select the schedule row, Enter to edit
2. focus Repeat select in the date picker, ArrowDown once, Enter
3. Save
4. toolbar Enter Now

**Observed result**

After the edit and Enter Now the schedule's next date went 23/06/2029 to 23/06/2031. Each Enter Now also posted a 10.00 transaction dated today 14/12/2026. Edit and Enter Now are in one BEGIN/END window.

**After reload**

not checked

**Notes**

SCHED-03 (client helper vectors) comparison: the date delta is a result of the label I inferred by ArrowDown count; the label text was not read back (unverified). Chain is cumulative, each step starts from the previous result, so the starting dates are not the vectors in the issue table. Edit-frequency and Enter Now cannot be separated in time.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups; response: none |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Change Repeat to '9th Repeat option (every other month by date arithmetic)' then Enter Now

Fixture: [`enter_now/opt9.json`](enter_now/opt9.json) · operation `enter_now` · captured 2026-12-15

**Starting state**

Retained schedule 'AUD Sched daily' AUD Store 10.00 Vacation, next date 23/03/2027; app today 14/12/2026

**UI steps**

1. select the schedule row, Enter to edit
2. focus Repeat select in the date picker, ArrowDown once, Enter
3. Save
4. toolbar Enter Now

**Observed result**

After the edit and Enter Now the schedule's next date went 23/03/2027 to 23/05/2027. Each Enter Now also posted a 10.00 transaction dated today 14/12/2026. Edit and Enter Now are in one BEGIN/END window.

**After reload**

not checked

**Notes**

SCHED-03 (client helper vectors) comparison: the date delta is a result of the label I inferred by ArrowDown count; the label text was not read back (unverified). Chain is cumulative, each step starts from the previous result, so the starting dates are not the vectors in the issue table. Edit-frequency and Enter Now cannot be separated in time.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups; response: none |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Enter Now on scheduled split

Fixture: [`enter_now/scheduled_split.json`](enter_now/scheduled_split.json) · operation `enter_now` · captured 2026-12-15

**Starting state**

Scheduled split row 01/01/2027 30.00

**UI steps**

1. Ticked only the row, Enter Now

**Observed result**

Posted split row 30.00 dated 15/12/2026 with Groceries 20 and Vacation 10 lines; schedule moved 01/01/2027 -> 01/02/2027. Plan RTA read afterwards 1,010.00; Groceries and Vacation show Overspent (no assigned money).

**After reload**

not reloaded

**Notes**

SCHED-04.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_subtransactions, be_transactions |

## Enter Now on a scheduled card-payment transfer

Fixture: [`enter_now/scheduled_transfer.json`](enter_now/scheduled_transfer.json) · operation `enter_now` · captured 2026-12-15

**Starting state**

Scheduled row 01/01/2027 AUD Checking -> AUD Visa Monthly 10.00; Checking 920 before (after earlier rows)

**UI steps**

1. Ticked only the scheduled row, Enter Now

**Observed result**

Posted on Checking: payee 'Payment: AUD Visa', category 'Credit Card Payments: AUD Visa', outflow 10.00 dated 15/12/2026; schedule moved 01/01/2027 -> 01/02/2027. Visa register shows the other side: payee 'Payment: AUD Checking', inflow 10.00, no category; Visa balance 0.00 -> 10.00 (sidebar). Plan RTA read afterwards: 1,010.00 (not read immediately before, baseline 1,000.00).

**After reload**

not reloaded

**Notes**

SCHED-04. Both sides read from the registers. Credit Card Payments category Available/Activity not read.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_payees, be_transactions |

## Change Repeat to 'Twice a month' then Enter Now

Fixture: [`enter_now/twice_a_month.json`](enter_now/twice_a_month.json) · operation `enter_now` · captured 2026-12-15

**Starting state**

Retained schedule 'AUD Sched daily' AUD Store 10.00 Vacation, next date 11/01/2027; app today 14/12/2026

**UI steps**

1. select the schedule row, Enter to edit
2. focus Repeat select in the date picker, ArrowDown once, Enter
3. Save
4. toolbar Enter Now

**Observed result**

After the edit and Enter Now the schedule's next date went 11/01/2027 to 26/01/2027. Each Enter Now also posted a 10.00 transaction dated today 14/12/2026. Edit and Enter Now are in one BEGIN/END window.

**After reload**

not checked

**Notes**

SCHED-03 (client helper vectors) comparison: the date delta is a result of the label I inferred by ArrowDown count; the label text was not read back (unverified). Chain is cumulative, each step starts from the previous result, so the starting dates are not the vectors in the issue table. Edit-frequency and Enter Now cannot be separated in time.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups; response: none |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |

## First Enter Now on Twice a month schedule from 31/01/2027

Fixture: [`enter_now/twice_a_month_31_first.json`](enter_now/twice_a_month_31_first.json) · operation `enter_now` · captured 2026-12-15

**Starting state**

Scheduled row 31/01/2027 Twice a month

**UI steps**

1. Ticked only that row, Enter Now

**Observed result**

Posted row dated 15/12/2026; schedule moved 31/01/2027 -> 16/02/2027.

**After reload**

not reloaded

**Notes**

SCHED-03.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Second Enter Now on Twice a month schedule

Fixture: [`enter_now/twice_a_month_31_second.json`](enter_now/twice_a_month_31_second.json) · operation `enter_now` · captured 2026-12-15

**Starting state**

Scheduled row 16/02/2027

**UI steps**

1. Ticked only that row, Enter Now

**Observed result**

Schedule moved 16/02/2027 -> 28/02/2027 (end of month); posted row dated 15/12/2026.

**After reload**

not reloaded

**Notes**

SCHED-03. A third Enter Now was not performed: an empty BEGIN/END mark window twice_a_month_31_third exists without any action; ignore it.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Change Repeat to 'Weekly' then Enter Now

Fixture: [`enter_now/weekly2.json`](enter_now/weekly2.json) · operation `enter_now` · captured 2026-12-15

**Starting state**

Retained schedule 'AUD Sched daily' AUD Store 10.00 Vacation, next date 21/12/2026; app today 14/12/2026

**UI steps**

1. select the schedule row, Enter to edit
2. focus Repeat select in the date picker, ArrowDown once, Enter
3. Save
4. toolbar Enter Now

**Observed result**

After the edit and Enter Now the schedule's next date went 21/12/2026 to 28/12/2026. Each Enter Now also posted a 10.00 transaction dated today 14/12/2026. Edit and Enter Now are in one BEGIN/END window.

**After reload**

not checked

**Notes**

SCHED-03 (client helper vectors) comparison: the date delta is a result of the label I inferred by ArrowDown count; the label text was not read back (unverified). Chain is cumulative, each step starts from the previous result, so the starting dates are not the vectors in the issue table. Edit-frequency and Enter Now cannot be separated in time.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups; response: be_monthly_subcategory_budget_calculations |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Enter Now on yearly 29 Feb schedule

Fixture: [`enter_now/yearly_29_feb_first.json`](enter_now/yearly_29_feb_first.json) · operation `enter_now` · captured 2026-12-15

**Starting state**

Scheduled row 29/02/2028 Yearly

**UI steps**

1. Ticked only that row, Enter Now

**Observed result**

Posted row dated 15/12/2026; schedule moved 29/02/2028 -> 28/02/2029 (non-leap year clamps to 28).

**After reload**

not reloaded

**Notes**

SCHED-03.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Second Enter Now on yearly 29 Feb schedule

Fixture: [`enter_now/yearly_29_feb_second.json`](enter_now/yearly_29_feb_second.json) · operation `enter_now` · captured 2026-12-15

**Starting state**

Scheduled row 28/02/2029

**UI steps**

1. Ticked only that row, Enter Now

**Observed result**

Schedule moved 28/02/2029 -> 28/02/2030; another posted row dated 15/12/2026.

**After reload**

not reloaded

**Notes**

SCHED-03. The next leap day (29/02/2032) was not reached, so whether the anchor 29 is remembered is unverified.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Monthly schedule with a past date and no amount

Fixture: [`validation/past_date_no_amount.json`](validation/past_date_no_amount.json) · operation `validation` · captured 2026-12-15

**Starting state**

AUD Checking with other schedules

**UI steps**

1. Add Transaction
2. date 01/11/2026 (past)
3. payee AUD Store
4. category Vacation
5. memo AUD sched invalid
6. amount left empty
7. Repeat select = Monthly (read back)
8. Save

**Observed result**

No validation message appeared and the form closed. Result: a posted row dated 01/11/2026 with no amount (0.00) and a scheduled row dated 01/01/2027 (no amount) with the same memo. There was no 01/12/2026 row.

**After reload**

After reload both rows were still there (posted 01/11/2026, scheduled 01/01/2027).

**Notes**

SCHED validation. YNAB accepted empty amount. The past-date handling (post a row, then schedule 01/01/2027) was read from the register; unverified why 01/12/2026 was skipped.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_scheduled_transaction_groups, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Not captured or blocked

- **create / month_end_and_29_feb** (uncaptured): Superseded: captured as scheduled/create/monthly_31, monthly_30, yearly_29_feb and twice_a_month_31.
- **enter_now / month_end_31** (uncaptured): Superseded: captured as scheduled/enter_now/monthly_31_first, _second and _third.
- **enter_now / month_end_31_retry** (uncaptured): Superseded: captured as scheduled/enter_now/monthly_31_first, _second and _third.
- **enter_now / weekly** (uncaptured): Superseded: captured as scheduled/enter_now/weekly2.
- **skip / skip_next** (uncaptured): No Skip control in the toolbar (Enter Now, Categorize, Flag, More) or in the More menu (Duplicate, Memo, Move to Account, Delete) of a selected schedule row.
