# Month rollover

Source: `ynab_web_undocumented`. Redacted observations of the YNAB web app made with ordinary UI actions on a synthetic test plan. They describe what was observed; they are not an API contract and are not for replaying private calls.

## Before the boundary: December state, nothing changed

Fixture: [`before_boundary/december.json`](before_boundary/december.json) · operation `before_boundary` · captured 2026-12-15

**Starting state**

Baseline: AUD Checking 1,000.00; AUD Car Loan -500.00; AUD Visa 0.00; AUD Mastercard 0.00; RTA 1,000.00; no targets/views/schedules (confirmed on screen: sidebar balances and RTA; all categories 0 before the first step). Then all eight setup cases were applied.

**UI steps**

1. reload
2. read plan, RTA breakdown (View Ready to Assign Breakdown, Escape)

**Observed result**

Dec 2026 (after reload): RTA 810.00 (breakdown: Inflow RTA transactions +1,000.00; Inflow from Debt Account +50.00; Assigned in December -200.00; Assigned in Future -40.00). Summary: left over 0.00, assigned 200.00, activity -255.00, available -55.00. Categories (assigned/activity/available): Groceries 50/-80/-30; Dining out 0/-60/-60; Entertainment 20/-55/-35; Phone & Internet 30/-40/-10; Vacation 100/0/100. Card payment categories: AUD Visa 0/+20/20; AUD Mastercard 0/+10/10; AUD Card C 0/-50/-50; AUD LOC 0/0/0. Accounts: AUD Checking 840.00; AUD Visa -105.00; AUD Mastercard -20.00; AUD Card C 50.00; AUD Car Loan -500.00; closed accounts 0.00.

**After reload**

Yes: this recording starts with a reload.

**Notes**

No change made. Breakdown opened and closed.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 6 | `GET /api/v2/user` | 200 | - |

## Before the boundary: January navigation preview, nothing changed

Fixture: [`before_boundary/january_preview.json`](before_boundary/january_preview.json) · operation `before_boundary` · captured 2026-12-15

**Starting state**

Dec as in before_boundary/december.

**UI steps**

1. next month budget
2. reload (lands on Jan 2027)
3. read plan, RTA breakdown (Escape)

**Observed result**

Jan 2027 (after reload, month arrow preview, today 2026-12-15): RTA 720.00 (breakdown: left over from December +850.00; Cash overspending in December -90.00; Assigned in January -40.00). Summary: left over 130.00, assigned 40.00, activity 0.00, available 170.00. Categories: Transportation 40/0/40; Vacation 0/0/100; Groceries, Dining out, Entertainment, Phone & Internet all 0/0/0. Card payment categories: AUD Visa 0/0/20; AUD Mastercard 0/0/10; AUD Card C 0/0/0. Accounts unchanged from December. Expected Income carry-forward not read in this window.

**After reload**

Yes: this recording starts with a reload on January.

**Notes**

No change made. This is a NAVIGATION PREVIEW; today is 2026-12-15. Cash overspending -90 = Groceries 30 + Entertainment cash share 10 + Phone share 0 + Card C 50 (decomposition inferred from batch B, unverified here).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 6 | `GET /api/v2/user` | 200 | - |

## Cash overspending, Dec vs Jan navigation preview (ROLL-01)

Fixture: [`preview/cash_overspending.json`](preview/cash_overspending.json) · operation `preview` · captured 2026-12-14

**Starting state**

Dec 2026: RTA $1,000.00, all categories $0.00, AUD Checking $1,000.00.

**UI steps**

1. Assign 50 to Groceries (Dec)
2. AUD Checking register > Add Transaction: date 10/12/2026, payee AUD Store, category Groceries, outflow 80 > Save
3. Plan
4. next month budget
5. previous month budget

**Observed result**

Dec: Groceries assigned $50.00, activity -$80.00, available -$30.00 (Overspent); RTA $950.00; Checking $920.00. Jan preview: Groceries $0.00/$0.00/$0.00; RTA $920.00. Jan RTA breakdown (seen on later opens): "Cash overspending in December -$30.00".

**After reload**

Not reloaded per scenario. One reload was done after the batch restore, which only shows the baseline.

**Notes**

Jan 2027 values are a NAVIGATION PREVIEW (month arrow, today 2026-12-14), not an actual rollover. The Jan breakdown was opened in this scenario state right after the END mark and in later scenarios, not inside this window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Credit overspending with nothing assigned (ROLL-02)

Fixture: [`preview/credit_overspending.json`](preview/credit_overspending.json) · operation `preview` · captured 2026-12-14

**Starting state**

After cash_overspending: Dec RTA $950.00; AUD Visa $0.00.

**UI steps**

1. AUD Visa register > Add Transaction: date 10/12/2026, payee AUD Cafe, category Dining out, outflow 60 > Save
2. Plan
3. View Ready to Assign Breakdown (Dec), Escape
4. next month budget
5. View Ready to Assign Breakdown (Jan), Escape
6. previous month budget

**Observed result**

Dec: Dining out $0.00/-$60.00/-$60.00; AUD Visa -$60.00; AUD Visa payment category $0.00/$0.00/$0.00; RTA $950.00. Jan preview: Dining out $0.00 all columns; Visa payment category $0.00; RTA $920.00; breakdown: left over from December +$950.00, cash overspending in December -$30.00 (Groceries only), total +$920.00.

**After reload**

Not reloaded per scenario. One reload was done after the batch restore, which only shows the baseline.

**Notes**

Jan 2027 values are a NAVIGATION PREVIEW (month arrow, today 2026-12-14), not an actual rollover. The card overspending did not reduce Jan RTA.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Unassigned money and the Jan Ready to Assign breakdown (ROLL-07)

Fixture: [`preview/leftover_ready_to_assign.json`](preview/leftover_ready_to_assign.json) · operation `preview` · captured 2026-12-14

**Starting state**

Cases 1-5 in place.

**UI steps**

1. Plan
2. View Ready to Assign Breakdown (Dec), Escape
3. next month budget
4. View Ready to Assign Breakdown (Jan), Escape
5. previous month budget

**Observed result**

Dec RTA $830.00; breakdown: inflows to RTA +$1,000.00, assigned in December -$170.00, total +$830.00. Jan preview RTA $790.00; breakdown: "Ready to Assign left over from December" +$830.00, "Cash overspending in December" -$40.00, total +$790.00.

**After reload**

Not reloaded per scenario. One reload was done after the batch restore, which only shows the baseline.

**Notes**

Jan 2027 values are a NAVIGATION PREVIEW (month arrow, today 2026-12-14), not an actual rollover. Read-only. No deleted or inaccessible account reference was tested. The window produced NO first-party request (an observation, not a claim the feature is client-only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Cash and card spending in one underfunded category (ROLL-03)

Fixture: [`preview/mixed_overspending.json`](preview/mixed_overspending.json) · operation `preview` · captured 2026-12-14

**Starting state**

After credit_overspending: Dec RTA $950.00, Checking $920.00, Visa -$60.00.

**UI steps**

1. Assign 20 to Entertainment (Dec)
2. AUD Checking register > Add Transaction: date 10/12/2026, payee AUD Cafe, category Entertainment, outflow 30 > Save
3. AUD Visa register > Add Transaction: date 10/12/2026, payee AUD Store, category Entertainment, outflow 25 > Save
4. Plan
5. View Ready to Assign Breakdown (Dec), Escape
6. next month budget
7. View Ready to Assign Breakdown (Jan), Escape
8. previous month budget

**Observed result**

Dec: Entertainment $20.00/-$55.00/-$35.00; RTA $930.00; Visa -$85.00; Visa payment category $0.00. Jan preview: Entertainment $0.00; RTA $890.00; breakdown: +$930.00 left over, -$40.00 cash overspending in December (Groceries $30 + $10), total +$890.00.

**After reload**

Not reloaded per scenario. One reload was done after the batch restore, which only shows the baseline.

**Notes**

Jan 2027 values are a NAVIGATION PREVIEW (month arrow, today 2026-12-14), not an actual rollover. The arithmetic implies $10 of Entertainment counted as cash overspending ($30 cash minus $20 assigned) and the $25 card part did not reduce RTA; this is inferred from the totals, the app shows no per-category split. The first category entry attempt was cancelled because the payee autofilled a category.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Negative Available in Jan preview and card payment retention (ROLL-06)

Fixture: [`preview/negative_available_navigation_reset.json`](preview/negative_available_navigation_reset.json) · operation `preview` · captured 2026-12-14

**Starting state**

All cases 1-9 in place.

**UI steps**

1. Plan
2. View Ready to Assign Breakdown (Dec), Escape
3. next month budget
4. View Ready to Assign Breakdown (Jan), Escape
5. previous month budget

**Observed result**

Dec: Groceries -$30.00, Dining out -$60.00, Entertainment -$25.00, Phone -$10.00, Mastercard payment -$50.00, Visa payment $10.00. Jan preview: all of those categories show $0.00 available except Visa payment, which keeps $10.00; RTA $720.00.

**After reload**

Not reloaded per scenario. One reload was done after the batch restore, which only shows the baseline.

**Notes**

Jan 2027 values are a NAVIGATION PREVIEW (month arrow, today 2026-12-14), not an actual rollover. Read-only. The navigation reset to $0.00 is not evidence of what an actual rollover does. The window produced NO first-party request (an observation, not a claim the feature is client-only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Assign in Jan and observe both months

Fixture: [`preview/next_month_preassignment.json`](preview/next_month_preassignment.json) · operation `preview` · captured 2026-12-14

**Starting state**

Dec RTA $830.00, Jan RTA $790.00, Assigned in Future Months $0.00.

**UI steps**

1. next month budget
2. assign 40 to Transportation (Jan)
3. View Ready to Assign Breakdown (Jan), Escape
4. previous month budget
5. View Ready to Assign Breakdown (Dec), Escape

**Observed result**

Jan preview: Transportation $40.00/$0.00/$40.00; RTA $750.00; breakdown +$830.00 left over, -$40.00 cash overspending, -$40.00 assigned in January. Dec: RTA $790.00; Assigned in Future Months $40.00 (January $40.00); breakdown +$1,000.00 inflows, -$170.00 assigned in December, -$40.00 assigned in future.

**After reload**

Not reloaded per scenario. One reload was done after the batch restore, which only shows the baseline.

**Notes**

Jan 2027 values are a NAVIGATION PREVIEW (month arrow, today 2026-12-14), not an actual rollover.

**Public v1 API (#330, separate corpus)**

PATCH /plans/{plan_id}/months/{month}/categories/{category_id}

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Positive Available carried into the preview month

Fixture: [`preview/positive_available.json`](preview/positive_available.json) · operation `preview` · captured 2026-12-14

**Starting state**

After refund_after_overspending: Dec RTA $930.00.

**UI steps**

1. Assign 100 to Vacation (Dec)
2. Plan
3. View Ready to Assign Breakdown (Dec), Escape
4. next month budget
5. View Ready to Assign Breakdown (Jan), Escape
6. previous month budget

**Observed result**

Dec: Vacation $100.00/$0.00/$100.00; RTA $830.00. Jan preview: Vacation assigned $0.00, activity $0.00, available $100.00; Left Over from Last Month $100.00; RTA $790.00 (breakdown +$830.00 left over, -$40.00 cash overspending).

**After reload**

Not reloaded per scenario. One reload was done after the batch restore, which only shows the baseline.

**Notes**

Jan 2027 values are a NAVIGATION PREVIEW (month arrow, today 2026-12-14), not an actual rollover.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Overpay a card so its balance is positive (ROLL-04)

Fixture: [`preview/positive_card_balance.json`](preview/positive_card_balance.json) · operation `preview` · captured 2026-12-14

**Starting state**

Mastercard -$20.00 with payment category available $20.00; Checking $890.00; Dec RTA $760.00; Jan RTA $720.00.

**UI steps**

1. AUD Mastercard register > Add Transaction: date 14/12/2026, payee Transfer : AUD Checking, inflow 70 > Save
2. Plan
3. View Ready to Assign Breakdown (Dec), Escape
4. next month budget
5. View Ready to Assign Breakdown (Jan), Escape
6. previous month budget

**Observed result**

Register row shows "Payment: AUD Checking" with category "Credit Card Payments: AUD Mastercard", $70.00. Dec: Mastercard +$50.00; Checking $820.00; Mastercard payment category activity -$50.00, available -$50.00; RTA $810.00; breakdown: inflows +$1,000.00, "Inflow from Debt Account" +$50.00, assigned -$200.00, assigned in future -$40.00. Jan preview: Mastercard balance $50.00; its payment category $0.00; Visa payment $10.00; RTA $720.00; breakdown +$850.00 left over, -$90.00 cash overspending in December, -$40.00 assigned in January.

**After reload**

Not reloaded per scenario. One reload was done after the batch restore, which only shows the baseline.

**Notes**

Jan 2027 values are a NAVIGATION PREVIEW (month arrow, today 2026-12-14), not an actual rollover. The -$50.00 payment category is included in the Jan cash overspending figure ($90 = $40 + $50).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_accounts, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_payees, be_transactions |

## Card refund into the overspent category, same month (ROLL-03 refunds)

Fixture: [`preview/refund_after_overspending.json`](preview/refund_after_overspending.json) · operation `preview` · captured 2026-12-14

**Starting state**

After mixed_overspending: Entertainment available -$35.00, Visa -$85.00.

**UI steps**

1. AUD Visa register > Add Transaction: date 12/12/2026, payee AUD Store, category Entertainment, inflow 10 > Save
2. Plan
3. View Ready to Assign Breakdown (Dec), Escape
4. next month budget
5. View Ready to Assign Breakdown (Jan), Escape
6. previous month budget

**Observed result**

Dec: Entertainment $20.00/-$45.00/-$25.00; Visa -$75.00; Visa payment category $0.00; RTA $930.00. Jan preview: unchanged, RTA $890.00 with -$40.00 cash overspending.

**After reload**

Not reloaded per scenario. One reload was done after the batch restore, which only shows the baseline.

**Notes**

Jan 2027 values are a NAVIGATION PREVIEW (month arrow, today 2026-12-14), not an actual rollover. The refund did not change the Jan cash overspending amount. Refunds arriving after a real boundary are not covered.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Same-date purchases on two cards, Visa entered first (ROLL-05)

Fixture: [`preview/same_date_multi_card.json`](preview/same_date_multi_card.json) · operation `preview` · captured 2026-12-14

**Starting state**

Cases 1-7 in place; Phone & Internet $0.00.

**UI steps**

1. Assign 30 to Phone & Internet (Dec)
2. AUD Visa register > Add Transaction: date 11/12/2026, payee AUD Phone A, category Phone & Internet, outflow 20 > Save
3. AUD Mastercard register > Add Transaction: date 11/12/2026, payee AUD Phone B, category Phone & Internet, outflow 20 > Save
4. Plan
5. View Ready to Assign Breakdown (Dec), Escape
6. next month budget
7. View Ready to Assign Breakdown (Jan), Escape
8. previous month budget

**Observed result**

Entry order Visa then Mastercard. Phone & Internet $30.00/-$40.00/-$10.00; AUD Visa payment category activity and available $10.00; AUD Mastercard payment category $20.00; Visa -$95.00, Mastercard -$20.00; RTA $760.00. Jan preview: Phone $0.00; Visa payment available $10.00, Mastercard $20.00 (both retained); RTA $720.00.

**After reload**

Not reloaded per scenario. One reload was done after the batch restore, which only shows the baseline.

**Notes**

Jan 2027 values are a NAVIGATION PREVIEW (month arrow, today 2026-12-14), not an actual rollover. Mastercard (entered second) was funded in full and Visa got the remaining $10.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Same-date purchases on two cards, Mastercard entered first (ROLL-05)

Fixture: [`preview/same_date_multi_card_reverse_entry.json`](preview/same_date_multi_card_reverse_entry.json) · operation `preview` · captured 2026-12-14

**Starting state**

The two Phone transactions from same_date_multi_card present; assignment $30.00 kept.

**UI steps**

1. All Accounts > select both Phone transactions > More > Delete
2. AUD Mastercard register > Add Transaction: date 11/12/2026, payee AUD Phone B, category Phone & Internet, outflow 20 > Save
3. AUD Visa register > Add Transaction: date 11/12/2026, payee AUD Phone A, category Phone & Internet, outflow 20 > Save
4. Plan
5. View Ready to Assign Breakdown (Dec), Escape
6. next month budget
7. View Ready to Assign Breakdown (Jan), Escape
8. previous month budget

**Observed result**

After delete: Phone available $30.00, both payment categories $0.00 from these. Entry order Mastercard then Visa. Phone & Internet $30.00/-$40.00/-$10.00; AUD Visa payment category activity and available $10.00; AUD Mastercard payment category $20.00; Visa -$95.00, Mastercard -$20.00; RTA $760.00. Jan preview: Phone $0.00; Visa payment available $10.00, Mastercard $20.00 (both retained); RTA $720.00.

**After reload**

Not reloaded per scenario. One reload was done after the batch restore, which only shows the baseline.

**Notes**

Jan 2027 values are a NAVIGATION PREVIEW (month arrow, today 2026-12-14), not an actual rollover. Same split as with Visa entered first (Mastercard $20, Visa $10), so entry order did not decide it in this test. What did (account order, name, something else) is unverified.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |
| 3 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Setup: cash overspending Groceries (ROLL-01)

Fixture: [`setup/cash_overspending.json`](setup/cash_overspending.json) · operation `setup` · captured 2026-12-15

**Starting state**

Baseline: AUD Checking 1,000.00; AUD Car Loan -500.00; AUD Visa 0.00; AUD Mastercard 0.00; RTA 1,000.00; no targets/views/schedules (confirmed on screen: sidebar balances and RTA; all categories 0 before the first step).

**UI steps**

1. Plan: click Groceries Assigned cell, fill 50, Enter
2. AUD Checking > Add Transaction: date 15/12/2026 (default), payee AUD Store, category Groceries, outflow 80, Save

**Observed result**

Dec: Groceries assigned 50.00 / activity -80.00 / available -30.00; Visa payment category 0.00; AUD Checking 920.00; RTA 950.00; no card involved.

**After reload**

Not reloaded in this window; one reload happened in before_boundary/december and the values below are as shown there.

**Notes**

ROLL-01. Row left in the app default cleared state (uncleared). A first click on a wrong cell opened an Activity popup that was closed with Escape; no change made.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Setup: credit overspending Dining out (ROLL-02)

Fixture: [`setup/credit_overspending.json`](setup/credit_overspending.json) · operation `setup` · captured 2026-12-15

**Starting state**

After cash_overspending: Dining out 0/0/0, RTA 950.00, AUD Visa 0.00.

**UI steps**

1. AUD Visa $0.00 register > Add Transaction: 15/12/2026, payee AUD Cafe, category Dining out, outflow 60, Save

**Observed result**

Dec: Dining out assigned 0.00 / activity -60.00 / available -60.00; AUD Visa -60.00; Visa payment category 0.00/0.00/0.00; RTA 950.00.

**After reload**

Not reloaded in this window; one reload happened in before_boundary/december and the values below are as shown there.

**Notes**

ROLL-02. No assignment to Dining out (0).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Setup: Cost to Be Me expected income 1000 (#329)

Fixture: [`setup/expected_income.json`](setup/expected_income.json) · operation `setup` · captured 2026-12-15

**Starting state**

Vacation row was still ticked; unticked it so the summary panel showed 'Enter your expected income'.

**UI steps**

1. click Enter your expected income
2. clear the pre-filled field, type 1000.00
3. Save

**Observed result**

Cost to Be Me: December's Targets 0.00, Expected Income 1,000.00. RTA unchanged (850.00).

**After reload**

Not reloaded in this window; one reload happened in before_boundary/december and the values below are as shown there.

**Notes**

#329 carry-forward value; must survive into January.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_expected_income; response: none |

## Setup: mixed cash and card overspending Entertainment (ROLL-03)

Fixture: [`setup/mixed_overspending.json`](setup/mixed_overspending.json) · operation `setup` · captured 2026-12-15

**Starting state**

After credit_overspending: RTA 950.00; Entertainment 0/0/0.

**UI steps**

1. AUD Checking > Add Transaction 15/12/2026, AUD Cinema, Entertainment, outflow 30, Save
2. AUD Visa > Add Transaction 15/12/2026, AUD Cinema, Entertainment, outflow 25, Save
3. Plan: Entertainment Assigned cell, fill 20, Enter (see notes)

**Observed result**

Dec: Entertainment assigned 20.00 / activity -55.00 / available -35.00; AUD Checking 890.00; AUD Visa -85.00; Visa payment category 0.00 (assigned 0, nothing to cover); RTA 930.00. Refund of 10.00 NOT entered (due after the boundary).

**After reload**

Not reloaded in this window; one reload happened in before_boundary/december and the values below are as shown there.

**Notes**

ROLL-03. ORDER DEVIATION: the first assign attempt silently did not take, the two transactions were entered with Entertainment at 0 assigned, and the assignment of 20 was made afterwards outside the marked window (final state identical to assigning first; the card payment category stayed 0 in the final state).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Setup: January pre-assignment of 40.00 to Transportation (ROLL-07)

Fixture: [`setup/next_month_preassignment.json`](setup/next_month_preassignment.json) · operation `setup` · captured 2026-12-15

**Starting state**

Dec RTA 850.00; January preview RTA 760.00.

**UI steps**

1. next month budget (Jan 2027)
2. Transportation Assigned cell, fill 40, Enter
3. previous month budget

**Observed result**

Jan: Transportation 40/0/40; Jan RTA 720.00. Dec: 'Assigned in Future' -40.00, Dec RTA 810.00.

**After reload**

Not reloaded in this window; one reload happened in before_boundary/december and the values below are as shown there.

**Notes**

ROLL-07. Entered in January, not a future-dated transaction row.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Setup: positive Available Vacation

Fixture: [`setup/positive_available.json`](setup/positive_available.json) · operation `setup` · captured 2026-12-15

**Starting state**

RTA 950.00; Vacation 0/0/0.

**UI steps**

1. Plan: Vacation Assigned cell, fill 100, Enter

**Observed result**

Dec: Vacation assigned 100.00 / activity 0 / available 100.00; RTA 850.00.

**After reload**

Not reloaded in this window; one reload happened in before_boundary/december and the values below are as shown there.

**Notes**

No spending.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Setup: positive balance on a new unlinked credit card (ROLL-04)

Fixture: [`setup/positive_card_balance.json`](setup/positive_card_balance.json) · operation `setup` · captured 2026-12-15

**Starting state**

RTA 900.00; accounts: Checking 890.00, Visa -105.00, Mastercard -20.00.

**UI steps**

1. Add Account > Add an Unlinked Account
2. nickname AUD Card C
3. Select account type... > Credit Card
4. balance 0.00
5. Next, Done
6. AUD Checking > Add Transaction: payee To/From AUD Card C (transfer), outflow 50, date 15/12/2026, Save

**Observed result**

AUD Card C +50.00; AUD Checking 840.00; Card C payment category assigned 0 / activity -50.00 / available -50.00; RTA 950.00 (RTA breakdown later shows Inflow from Debt Account +50.00).

**After reload**

Not reloaded in this window; one reload happened in before_boundary/december and the values below are as shown there.

**Notes**

ROLL-04. Payment category goes negative: positive card balance has no category cover.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/direct_import/budgets/{id}/accounts` | 201 | - |
| 2 | `GET /api/direct_import/authorizations` | 200 | - |
| 3 | `GET /api/direct_import/budgets/{id}/accounts` | 200 | - |
| 4 | `GET /api/direct_import/institutions` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_monthly_account_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_payees, be_subcategories, be_transactions |
| 8 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_accounts, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_payees, be_transactions |

## Setup: same-date purchases on two cards, Phone & Internet (ROLL-05)

Fixture: [`setup/same_date_multi_card.json`](setup/same_date_multi_card.json) · operation `setup` · captured 2026-12-15

**Starting state**

After mixed_overspending: RTA 930.00; Phone & Internet 0/0/0.

**UI steps**

1. Plan: Phone & Internet Assigned cell, fill 30, Enter
2. AUD Visa > Add Transaction 15/12/2026, AUD Phone A, Phone & Internet, outflow 20, Save (entered first)
3. AUD Mastercard > Add Transaction 15/12/2026, AUD Phone B, Phone & Internet, outflow 20, Save (entered second)

**Observed result**

Dec: Phone & Internet assigned 30.00 / activity -40.00 / available -10.00; Visa payment category assigned 0 / activity +20.00 / available 20.00; Mastercard payment category 0 / +10.00 / 10.00; AUD Visa -105.00; AUD Mastercard -20.00; RTA 900.00.

**After reload**

Not reloaded in this window; one reload happened in before_boundary/december and the values below are as shown there.

**Notes**

ROLL-05. An earlier attempt in the same window failed (the account link click matched the payment category, and the assign did not take); nothing was changed by it and the scenario was re-recorded. DIFFERENCE vs batch B case 8: there Visa-first gave Visa 10 / Mastercard 20; here Visa-first gave Visa 20 / Mastercard 10. The cause is unverified (earlier entry order, amounts and other categories differ).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_payees, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Not captured or blocked

- **rollover / cash_overspending_actual_boundary** (uncaptured): Waiting for the real month boundary on 2027-01-01. The starting state is set up (month_rollover/setup and month_rollover/before_boundary); see issue #354.
- **rollover / credit_overspending_actual_boundary** (uncaptured): Waiting for the real month boundary on 2027-01-01. The starting state is set up (month_rollover/setup and month_rollover/before_boundary); see issue #354.
- **rollover / leftover_ready_to_assign_actual_boundary** (uncaptured): Waiting for the real month boundary on 2027-01-01. The starting state is set up (month_rollover/setup and month_rollover/before_boundary); see issue #354.
- **rollover / mixed_overspending_actual_boundary** (uncaptured): Waiting for the real month boundary on 2027-01-01. The starting state is set up (month_rollover/setup and month_rollover/before_boundary); see issue #354.
- **rollover / negative_available_navigation_reset_actual_boundary** (uncaptured): Waiting for the real month boundary on 2027-01-01. The starting state is set up (month_rollover/setup and month_rollover/before_boundary); see issue #354.
- **rollover / positive_card_balance_actual_boundary** (uncaptured): Waiting for the real month boundary on 2027-01-01. The starting state is set up (month_rollover/setup and month_rollover/before_boundary); see issue #354.
- **rollover / refund_after_overspending_actual_boundary** (uncaptured): Waiting for the real month boundary on 2027-01-01. The starting state is set up (month_rollover/setup and month_rollover/before_boundary); see issue #354.
- **rollover / same_date_multi_card_actual_boundary** (uncaptured): Waiting for the real month boundary on 2027-01-01. The starting state is set up (month_rollover/setup and month_rollover/before_boundary); see issue #354.
