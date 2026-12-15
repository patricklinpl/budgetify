# Loans

Source: `ynab_web_undocumented`. Redacted observations of the YNAB web app made with ordinary UI actions on a synthetic test plan. They describe what was observed; they are not an API contract and are not for replaying private calls.

## Add a 20.00 fee/charge

Fixture: [`activity/add_fee.json`](activity/add_fee.json) · operation `activity` · captured 2026-12-14

**Starting state**

AUD Car Loan -452.08 with one 50.00 payment (see payment scenario)

**UI steps**

1. Add Activity
2. Add Fee or Charge
3. fill Amount 20.00
4. fill Memo 'AUD fee 1'
5. Save

**Observed result**

Record New Charge dialog (charges other than interest or escrow; reminder to set money aside in the plan). After Save: balance shown as -472.08 (452.08 + 20.00), Other Activity group now has 2 items, -520.00: 'Initial Balance -500.00' and '-$20.00 Charge on December 14: AUD fee 1'. Checking unchanged.

**After reload**

Not checked before undo.

**Notes**

Requirement LOAN-03, LOAN-07 (create part only). The activity rows are not exposed as controls to drive.py, so Edit Charge/Delete Charge (LOAN-07) could NOT be exercised: uncaptured. Restore via the register Undo button (undid the fee, then the payment). Add Credit and Add Interest were offered in the Add Activity menu but not exercised (uncaptured).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations |

## Edit loan interest rate and minimum payment

Fixture: [`edit/change_rate_and_minimum.json`](edit/change_rate_and_minimum.json) · operation `edit` · captured 2026-12-14

**Starting state**

AUD Car Loan -500.00, Auto Loan, 5% interest, minimum 50.00, payoff Nov 2027 (11 payments), 'Updated never', no paired category; AUD Checking 1,000.00

**UI steps**

1. Edit Account (pencil)
2. fill Minimum Monthly Payment 75.00
3. fill Interest Rate (%) 6
4. Save
5. reload

**Observed result**

Edit Account dialog has: Account Nickname, Account Notes, Today's Balance (note: adjustment transaction created automatically if changed), Loan Type select (Mortgage, Auto Loan, Student Loan, Personal Loan, Medical Debt, Other Debt), Minimum Monthly Payment, Interest Rate (%), Pair with a Plan Category, Bank Connection, Delete Account. After Save: Interest Rate 6%, Minimum Payment 75.00, payoff date Nov 2027 -> Jul 2027; balance 500.00 and activity unchanged (no payment/adjustment rows).

**After reload**

6%, 75.00, Jul 2027 persisted after reload.

**Notes**

Requirements LOAN-01 (partial), LOAN-MORTGAGE-01 not covered. Restored: 50.00 and 5, reload shows 5%, 50.00, Nov 2027, 500.00. Window includes the reload (user fetch + catalog).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_accounts; response: be_monthly_account_calculations |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Record a 50.00 loan payment from AUD Checking

Fixture: [`payment/record_payment_from_checking.json`](payment/record_payment_from_checking.json) · operation `payment` · captured 2026-12-14

**Starting state**

AUD Car Loan -500.00, Auto Loan, 5% interest, minimum 50.00, payoff Nov 2027 (11 payments), 'Updated never', no paired category; AUD Checking 1,000.00

**UI steps**

1. AUD Car Loan
2. Add Activity
3. Add Payment
4. fill Payment Amount 50.00
5. fill Memo 'AUD loan payment 1' (From Account defaulted to AUD Checking, date 14/12/2026)
6. Save

**Observed result**

Record Payment dialog (text: appears here and as a transaction in the paying account; YNAB estimates principal/interest). After Save: loan balance 500.00 -> 452.08; Payments row '$50.00 from AUD Checking on December 14: AUD loan payment 1'; 'Interest Charges This Month Estimated -2.08'; payoff date Nov 2027 -> Oct 2027 (10 months); AUD Checking 1,000.00 -> 950.00. A 'jump to the other side of this transfer' control is shown.

**After reload**

Not reloaded before undoing; restored with Undo (see notes).

**Notes**

Requirements LOAN-04. No paired category exists so no category effect observed. Only /api/v1/catalog sync requests in the window. Restore: the Undo button on AUD Checking register undid this payment; after reload Checking 1,000.00 and Car Loan -500.00.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_payees, be_transactions |

## Pay off the loan with transfers from Checking

Fixture: [`payoff/transfer_full_balance.json`](payoff/transfer_full_balance.json) · operation `payoff` · captured 2026-12-14

**Starting state**

AUD Checking $1,000.00, AUD Car Loan -$500.00 (5%, payment $50.00).

**UI steps**

1. AUD Checking > Add Transaction
2. payee typed Transfer > Payment: AUD Car Loan
3. outflow 500.00, date 14/12/2026, no category
4. Save
5. viewed AUD Car Loan (balance -$2.08)
6. AUD Checking > Add Transaction, same payee, outflow 2.08
7. Save
8. AUD Car Loan

**Observed result**

After 500.00 the loan showed -$2.08, not 0.00 (equals one month of 5% on 500.00; the app's inference of interest is unverified, see payload). After the second 2.08 transfer the loan showed $0.00, AUD Checking $497.92, Payoff Date '--'. Both Checking rows say 'This needs a category' and saving without one was allowed. The loan page shows a banner 'Another debt bites the dust. This calls for confetti. We're loading the cannon.' with 'Let's Celebrate' and an X, plus 'You did it! You paid off your loan in 1 month' and 'You saved $9.70 in interest and paid it off 10 months earlier.'

**After reload**

Not reloaded before opening the celebration.

**Notes**

No modal or confetti appeared by itself on arrival; only the banner. Payload: each save sent a pair of transfer transaction groups only (no interest transaction in the request). The response to the first showed the loan's uncleared balance as 497920 (500000 payment minus 2080), so the 2.08 is reflected server-side or by calculation; the mechanism is unverified. No confetti until Let's Celebrate was clicked.

**Public v1 API (#330, separate corpus)**

POST /plans/{plan_id}/transactions (transfer payee)

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_accounts, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_payees, be_transactions |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_payees, be_transactions |

## Payoff simulator: monthly payment and one-time extra

Fixture: [`simulator/open_and_adjust.json`](simulator/open_and_adjust.json) · operation `simulator` · captured 2026-12-14

**Starting state**

AUD Car Loan -500.00, Auto Loan, 5% interest, minimum 50.00, payoff Nov 2027 (11 payments), 'Updated never', no paired category; AUD Checking 1,000.00

**UI steps**

1. AUD Car Loan
2. Open Payoff Simulator
3. fill Monthly Payment 100.00 + Tab
4. fill One time extra (Dec) 200.00 + Tab
5. Reset all changes
6. Done
7. reload

**Observed result**

Simulator panel: Required Minimum Payment 50.00; payoff date Nov 2027 / 11 payments remaining. Monthly 100.00 -> payoff Jun 2027 ('Your original payoff date is Nov 2027'). Adding one-time extra 200.00 in Dec -> Mar 2027. 'Reset all changes' put monthly payment back to 50.00 and cleared the extra. Done closed the panel.

**After reload**

Loan dashboard unchanged after reload: 500.00, 5%, 50.00, Nov 2027.

**Notes**

Requirement LOAN-02 (client calc, C). Only /api/v1/catalog syncs and the reload's user fetch appear in the window (the window includes the reload); no simulator-specific request observed, i.e. NO first-party request was attributable to simulator changes (observation, not a claim the feature is client-only). Interest/total figures not recorded; the 'Share Your Progress' control was not touched.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 6 | `GET /api/v2/user` | 200 | - |

## Not captured or blocked

- **payment / escrow_extra_principal** (uncaptured): Add Activity offers only Payment, Credit, Fee or Charge, Interest for this Auto Loan (no escrow/extra principal option). No escrow (mortgage-only per LOAN-MORTGAGE-01) was tested.
- **target / payment_category_target** (uncaptured): The loan has no paired category; pairing would create a category in the plan (residue not removable with the available controls) and was not attempted. LOAN-06 not exercised.
