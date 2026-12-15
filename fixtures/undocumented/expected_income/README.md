# Expected Income

Source: `ynab_web_undocumented`. Redacted observations of the YNAB web app made with ordinary UI actions on a synthetic test plan. They describe what was observed; they are not an API contract and are not for replaying private calls.

## Change to 3000.00 then Cancel

Fixture: [`edit/change_then_cancel.json`](edit/change_then_cancel.json) · operation `edit` · captured 2026-12-14

**Starting state**

Expected Income $2,500.00.

**UI steps**

1. Edit your income
2. field showed 2,500.00 selected
3. replaced with 3000.00
4. Cancel

**Observed result**

Value stayed $2,500.00.

**After reload**

Still $2,500.00 after reload.

**Notes**

Cancel button used (Escape not tried). Ready to Assign stayed $1,000.00, AUD Checking $1,000.00, AUD Car Loan -$500.00, 2 transactions in All Accounts (checked on screen; transaction count re-checked after the first save and after the final restore). No write request was sent in the window (reload traffic only is expected after it).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 5 | `GET /api/v2/user` | 200 | - |

## Change to 1800.00 and save

Fixture: [`edit/change_value.json`](edit/change_value.json) · operation `edit` · captured 2026-12-14

**Starting state**

Expected Income $2,500.00.

**UI steps**

1. Edit your income
2. replaced with 1800.00
3. Save
4. reload

**Observed result**

Value $1,800.00.

**After reload**

Yes, $1,800.00.

**Notes**

Ready to Assign stayed $1,000.00, AUD Checking $1,000.00, AUD Car Loan -$500.00, 2 transactions in All Accounts (checked on screen; transaction count re-checked after the first save and after the final restore). Payload: the only changed entity sent was be_expected_income (id = the plan version id, field user_entered_income in milliunits, no month field seen in it). No transaction or monthly budget entity was sent, and the response returned no transaction or monthly calculation changes. How the service stores it beyond this is unverified.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_expected_income; response: none |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `GET /api/v2/user` | 200 | - |

## Clear to empty, and to 0

Fixture: [`edit/clear_to_zero.json`](edit/clear_to_zero.json) · operation `edit` · captured 2026-12-14

**Starting state**

Expected Income $1,800.00.

**UI steps**

1. Edit your income
2. cleared the field (empty)
3. Save
4. Enter your expected income
5. typed 1800.00
6. Save
7. Edit your income
8. cleared, typed 0
9. Save
10. reload

**Observed result**

Both an empty field and 0 were accepted with no validation message; each returned the block to the 'Enter your expected income' button. Reopening after the empty save showed 0.00.

**After reload**

Yes: 'Enter your expected income' after reload.

**Notes**

The window holds three saves (empty, 1800.00 to re-arm, 0); the first write exchange is the empty save. Ready to Assign stayed $1,000.00, AUD Checking $1,000.00, AUD Car Loan -$500.00, 2 transactions in All Accounts (checked on screen; transaction count re-checked after the first save and after the final restore). Payload: the only changed entity sent was be_expected_income (id = the plan version id, field user_entered_income in milliunits, no month field seen in it). No transaction or monthly budget entity was sent, and the response returned no transaction or monthly calculation changes. How the service stores it beyond this is unverified.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_expected_income; response: none |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_expected_income; response: none |
| 3 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_expected_income; response: none |
| 4 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 8 | `GET /api/v2/user` | 200 | - |

## Enter 2500.00 and save

Fixture: [`save/enter_amount.json`](save/enter_amount.json) · operation `save` · captured 2026-12-14

**Starting state**

Dec 2026, control showed "Enter your expected income".

**UI steps**

1. Enter your expected income
2. clicked the Expected Income field
3. cleared the pre-filled 0.00
4. typed 2500.00
5. Save

**Observed result**

Block shows 'Expected Income $2,500.00' and the button becomes 'Edit your income'. Undo became enabled. No transaction appeared.

**After reload**

See survives_reload.

**Notes**

Observed in an unmarked earlier attempt: the field opens pre-filled with 0.00; typing without clearing produced the text 0.002500 and Save stored user_entered_income 0 with no visible validation message. So a user_entered_income 0 record already existed before this window. Ready to Assign stayed $1,000.00, AUD Checking $1,000.00, AUD Car Loan -$500.00, 2 transactions in All Accounts (checked on screen; transaction count re-checked after the first save and after the final restore). Payload: the only changed entity sent was be_expected_income (id = the plan version id, field user_entered_income in milliunits, no month field seen in it). No transaction or monthly budget entity was sent, and the response returned no transaction or monthly calculation changes. How the service stores it beyond this is unverified.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_expected_income; response: none |

## Saved value survives reload

Fixture: [`save/survives_reload.json`](save/survives_reload.json) · operation `save` · captured 2026-12-14

**Starting state**

Expected Income $2,500.00 saved.

**UI steps**

1. reload the tab

**Observed result**

Expected Income still $2,500.00.

**After reload**

Yes.

**Notes**

Undo is disabled after reload. Ready to Assign stayed $1,000.00, AUD Checking $1,000.00, AUD Car Loan -$500.00, 2 transactions in All Accounts (checked on screen; transaction count re-checked after the first save and after the final restore).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 5 | `GET /api/v2/user` | 200 | - |

## Expected Income control in the current month

Fixture: [`view/current_month.json`](view/current_month.json) · operation `view` · captured 2026-12-14

**Starting state**

Dec 2026, no expected income ever entered, no category selected.

**UI steps**

1. viewed the right-hand summary panel

**Observed result**

Under December's Summary there is a 'Cost to Be Me' block: December's Targets $0.00, then a button 'Enter your expected income'.

**After reload**

Present on later reloads.

**Notes**

View only. Ready to Assign stayed $1,000.00, AUD Checking $1,000.00, AUD Car Loan -$500.00, 2 transactions in All Accounts (checked on screen; transaction count re-checked after the first save and after the final restore). The window may include a background sync of month budget entities (be_monthly_budgets) left from month setup or navigation; no be_expected_income was sent.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_monthly_budgets, be_monthly_subcategory_budgets; response: none |

## Future month has no control

Fixture: [`view/future_month.json`](view/future_month.json) · operation `view` · captured 2026-12-14

**Starting state**

Dec 2026.

**UI steps**

1. next month budget arrow (to Jan 2027)

**Observed result**

January's Summary shows Left Over, Assigned, Activity, Available only. No Cost to Be Me block and no control. The next-month arrow is disabled at Jan 2027.

**After reload**

Not checked (navigation only).

**Notes**

View only. Ready to Assign stayed $1,000.00, AUD Checking $1,000.00, AUD Car Loan -$500.00, 2 transactions in All Accounts (checked on screen; transaction count re-checked after the first save and after the final restore). The window may include a background sync of month budget entities (be_monthly_budgets) left from month setup or navigation; no be_expected_income was sent.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_monthly_budgets; response: none |

## Switch to Jan 2027 and back (navigation preview only)

Fixture: [`view/month_switch_after_save.json`](view/month_switch_after_save.json) · operation `view` · captured 2026-12-14

**Starting state**

Expected Income $1,800.00 saved in Dec 2026.

**UI steps**

1. next month budget
2. previous month budget

**Observed result**

Jan 2027 shows no Cost to Be Me block or expected income; back in Dec 2026 it shows $1,800.00.

**After reload**

Not reloaded in this scenario.

**Notes**

Navigation preview only; not a real month rollover. Ready to Assign stayed $1,000.00, AUD Checking $1,000.00, AUD Car Loan -$500.00, 2 transactions in All Accounts (checked on screen; transaction count re-checked after the first save and after the final restore). No first-party request was captured in the window.

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Past month has no control

Fixture: [`view/past_month.json`](view/past_month.json) · operation `view` · captured 2026-12-14

**Starting state**

Dec 2026.

**UI steps**

1. previous month budget arrow (to Nov 2026)

**Observed result**

November's Summary shows Left Over, Assigned, Activity, Available only. No Cost to Be Me block and no expected income control. The previous-month arrow is disabled at Nov 2026.

**After reload**

Not checked (navigation only).

**Notes**

View only. Ready to Assign stayed $1,000.00, AUD Checking $1,000.00, AUD Car Loan -$500.00, 2 transactions in All Accounts (checked on screen; transaction count re-checked after the first save and after the final restore). The window may include a background sync of month budget entities (be_monthly_budgets) left from month setup or navigation; no be_expected_income was sent.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_monthly_budgets, be_monthly_subcategory_budgets; response: none |

## Not captured or blocked

- **rollover / real_month_boundary** (uncaptured): Waiting for the real month boundary on 2027-01-01. The starting state is set up (month_rollover/setup and month_rollover/before_boundary); see issue #354.
