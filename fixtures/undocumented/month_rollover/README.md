# Month rollover

Source: `ynab_web_undocumented`. Redacted observations of the YNAB web app made with ordinary UI actions on a synthetic test plan. They describe what was observed; they are not an API contract and are not for replaying private calls.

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

## Not captured or blocked

- **rollover / cash_overspending_actual_boundary** (uncaptured): real month boundary not observable in this session; clock not changed
- **rollover / credit_overspending_actual_boundary** (uncaptured): real month boundary not observable in this session; clock not changed
- **rollover / leftover_ready_to_assign_actual_boundary** (uncaptured): real month boundary not observable in this session; clock not changed
- **rollover / mixed_overspending_actual_boundary** (uncaptured): real month boundary not observable in this session; clock not changed
- **rollover / negative_available_navigation_reset_actual_boundary** (uncaptured): real month boundary not observable in this session; clock not changed
- **rollover / positive_card_balance_actual_boundary** (uncaptured): real month boundary not observable in this session; clock not changed
- **rollover / refund_after_overspending_actual_boundary** (uncaptured): real month boundary not observable in this session; clock not changed
- **rollover / same_date_multi_card_actual_boundary** (uncaptured): real month boundary not observable in this session; clock not changed
