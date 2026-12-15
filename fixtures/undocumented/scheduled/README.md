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

## Not captured or blocked

- **create / month_end_and_29_feb** (uncaptured): Two attempts to set 31/01/2027 on a monthly schedule failed to change the Repeat value (windows month_end_31 and month_end_31_retry). 29 Feb 2028 not attempted: running low on reliable control of the Repeat select.
- **create / scheduled_split** (uncaptured): Not attempted in the time/effort available.
- **create / scheduled_transfer** (uncaptured): Not attempted in the time/effort available.
- **enter_now / month_end_31** (uncaptured): Not captured as intended: the repeat stayed Daily (+1 day), so month-end behaviour was not observed.
- **enter_now / month_end_31_retry** (uncaptured): Not captured as intended: the date fill did not apply and the repeat stayed Daily.
- **enter_now / weekly** (uncaptured): Mislabelled: the window recorded a second Daily schedule, not Weekly.
- **skip / skip_next** (uncaptured): No Skip control in the toolbar (Enter Now, Categorize, Flag, More) or in the More menu (Duplicate, Memo, Move to Account, Delete) of a selected schedule row.
- **validation / past_date_no_amount** (uncaptured): Not attempted; plain Add Transaction validation is covered by transactions/add/validation_*.
