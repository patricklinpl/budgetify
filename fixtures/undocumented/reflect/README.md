# Reflect

Source: `ynab_web_undocumented`. Redacted observations of the YNAB web app made with ordinary UI actions on a synthetic test plan. They describe what was observed; they are not an API contract and are not for replaying private calls.

## Open all Reflect reports, drill, change date range and filters

Fixture: [`reports/open_spending_breakdown.json`](reports/open_spending_breakdown.json) · operation `reports` · captured 2026-12-14

**Starting state**

Seeded in AUD Checking: Dec 2026 AUD Store 40 and 60 (Vacation), AUD Grocer 2 25 and 15 (Groceries), Nov 2026 AUD Store 30 (Vacation); Checking 830.00

**UI steps**

1. Reflect (Spending Breakdown)
2. click Vacation row
3. Close
4. Previous date range
5. Spending Trends, Net Worth, Income v Expense, Age of Money
6. Spending Trends > All Categories > untick Groceries > Done
7. reload
8. Spending Breakdown/Income v Expense/Net Worth
9. Net Worth > All Accounts > untick AUD Car Loan > Done
10. Select All on both filters, Next date range on Breakdown

**Observed result**

Tabs: Spending Breakdown, Spending Trends, Net Worth, Income v Expense, Age of Money; each has Export. Spending Breakdown Dec 2026: Vacation 100.00 (71%), Groceries 40.00 (29%); Categories/Groups tabs; clicking Vacation showed average monthly 140.00, daily 4.52, most frequent category Vacation (2 transactions), largest outflow AUD Store 60.00. Previous range: Nov 2026 Vacation 30.00 (100%). Trends Nov-Dec: avg 85.00, total 170.00; with Groceries unticked: total 130.00 and button '11 Selected Categories'. Net Worth Nov-Dec: 330.00, assets 830.00, debts -500.00. Income v Expense showed unexpected income rows (AUD Store 5.00, Manual Balance Adjustment -165.00 for Dec) from earlier batches' data. Age of Money: needs 10 transactions. Net Worth with Car Loan unticked: '7 Selected Accounts'.

**After reload**

Category filter (11 selected) and Nov-Dec range persisted after reload on Spending Trends. Filters/date range are per report: Breakdown stayed 'All Categories' and its own date range while Trends was filtered; Net Worth has no category filter.

**Notes**

#64 (no REFLECT requirement IDs looked up). Only POST /api/v1/catalog syncs and GET /api/v2/user (from reload) appear in the window: opening reports, drill-down, date range and filters caused no report-specific request (observation only). Restore: filters reset with Select All, Breakdown back to Dec 2026; the original ranges of other reports are unverified. Export not exercised.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 6 | `GET /api/v2/user` | 200 | - |
| 7 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
