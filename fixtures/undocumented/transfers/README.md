# Transactions: transfers

Source: `ynab_web_undocumented`. Redacted observations of the YNAB web app made with ordinary UI actions on a synthetic test plan. They describe what was observed; they are not an API contract and are not for replaying private calls.

## Transfer from AUD Checking to another on-budget account

Fixture: [`add/checking_to_budget_account.json`](add/checking_to_budget_account.json) · operation `add` · captured 2026-12-15

**Starting state**

AUD Checking 1,000.00; new unlinked Savings account AUD Savings G2 (type Savings, 0.00, created just before, setup outside the window); RTA 1,000.00

**UI steps**

1. Add Transaction on AUD Checking
2. payee 'Transfer : AUD Savings G2' (To/From AUD Savings G2)
3. memo AUD xfer g2
4. outflow 25.00
5. Save

**Observed result**

Category field showed 'Category not needed' (disabled) for a transfer between two on-budget accounts. Checking row: payee 'Transfer: AUD Savings G2', outflow 25.00, no category. Savings G2 row: payee 'Transfer: AUD Checking', inflow 25.00, no category. Checking 1,000.00 -> 975.00, Savings G2 0.00 -> 25.00. Plan RTA stays 1,000.00.

**After reload**

not reloaded in this step

**Notes**

TX-CASH-01. Account creation was setup outside the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_payees, be_transactions |

## Pay AUD Car Loan 50.00 from AUD Checking

Fixture: [`add/checking_to_car_loan.json`](add/checking_to_car_loan.json) · operation `add` · captured 2026-12-15

**Starting state**

Checking 1,010.00; AUD Car Loan -500.00 (loan account page: Auto Loan, 5% interest rate, 50.00 minimum payment)

**UI steps**

1. Add Transaction in AUD Checking
2. payee typed 'AUD Car Loan'
3. picked 'Payment: AUD Car Loan'
4. outflow 50
5. memo 'AUD memo loan'
6. Save (category left blank)

**Observed result**

Checking 1,010.00 to 960.00. Row saved with payee 'Payment: AUD Car Loan', category blank ('This needs a category'), outflow 50.00. Sidebar AUD Car Loan -500.00 to -452.08 (NOT -450.00). Loan page then showed Remaining Balance 452.08, 5% Interest Rate, 50.00 Minimum Payment, Payoff Date Oct 2027.

**After reload**

not checked yet

**Notes**

TX-PAY-01 style transfer to a loan; loan side reduced by 47.92, i.e. 2.08 less than the payment. The 2.08 equals 500 x 5% / 12 but the formula is unverified (the app may apply interest). Loan-side category not required by the app (no category auto-set for a loan payment, unlike a card). Did not edit the loan transaction.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_payees, be_transactions |

## Pay AUD Visa 40.00 from AUD Checking (credit card payment)

Fixture: [`add/checking_to_visa_payment.json`](add/checking_to_visa_payment.json) · operation `add` · captured 2026-12-15

**Starting state**

Checking working 1,010.00; AUD Visa 0.00; Credit Card Payments: AUD Visa Available 0.00

**UI steps**

1. Add Transaction in AUD Checking
2. payee typed 'AUD Visa'
3. picked 'To/From AUD Visa' payee option
4. category auto-set to 'Credit Card Payments: AUD Visa'
5. outflow 40
6. memo 'AUD memo pay'
7. Save

**Observed result**

Checking row shows payee 'Payment: AUD Visa', category 'Credit Card Payments: AUD Visa', outflow 40.00, Working 1,010.00 to 970.00. AUD Visa register shows counterpart 'Payment: AUD Checking' inflow 40.00 with the same memo and category; AUD Visa balance 0.00 to +40.00 (sidebar). Plan page: Credit Card Payments: AUD Visa row Assigned 0.00, Activity -40.00, Available -40.00 (payment category went negative because the card had no spending).

**After reload**

not checked yet

**Notes**

TX-PAY-01 (reference case used funded purchases; here no purchases so the payment category shows -40). Counterpart rows share memo. RTA value not read in this window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_accounts, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_payees, be_transactions |

## Credit card purchase on AUD Visa from a funded category

Fixture: [`card_spend/visa_purchase_funded.json`](card_spend/visa_purchase_funded.json) · operation `card_spend` · captured 2026-12-15

**Starting state**

Plan: Groceries assigned 100.00 (set before the window, RTA 950.00 = 1,000 + 50 inflow - 100); Credit Card Payments: AUD Visa 0.00/0.00/0.00; AUD Visa 0.00

**UI steps**

1. AUD Visa register
2. Add Transaction
3. payee AUD Grocer
4. category Groceries
5. outflow 25
6. memo 'AUD memo visa'
7. Save

**Observed result**

AUD Visa balance 0.00 to -25.00. Plan: Credit Card Payments: AUD Visa row Assigned 0.00, Activity +25.00, Available 25.00 (the money moved from Groceries into the payment category). Groceries row: 'Spent 25.00 of 100.00', Assigned 100.00, Activity -25.00 (Available cell not captured).

**After reload**

not checked yet

**Notes**

TX-PAY-01 (payment category funded by card spending). The 100.00 assignment to Groceries was a setup edit outside any BEGIN/END window and will be reset to 0 in the restore step.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Refund (inflow) on AUD Visa categorised to the same category

Fixture: [`card_spend/visa_refund.json`](card_spend/visa_refund.json) · operation `card_spend` · captured 2026-12-15

**Starting state**

AUD Visa -25.00; Groceries 100 assigned, -25 activity, 75 available; Credit Card Payments: AUD Visa available 25.00

**UI steps**

1. AUD Visa register
2. Add Transaction
3. payee AUD Grocer
4. category Groceries
5. inflow 10
6. memo 'AUD memo refund'
7. Save

**Observed result**

AUD Visa -25.00 to -15.00. Plan: Groceries 'Spent 15.00 of 100.00', Activity -15.00, Available 85.00. Credit Card Payments: AUD Visa Assigned 0.00, Activity 15.00, Available 15.00 (the payment category shrank by the refund).

**After reload**

not checked yet

**Notes**

TX-PAY-01 / TX-02 credit-positive case on the card. The category regained 10.00 and the payment category lost 10.00.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |

## Delete a transfer between on-budget accounts

Fixture: [`delete/budget_transfer.json`](delete/budget_transfer.json) · operation `delete` · captured 2026-12-15

**Starting state**

Checking 960.00, Savings G2 40.00, transfer 40.00 (row ticked with checkrow, selected showed exactly that row)

**UI steps**

1. More
2. Delete

**Observed result**

No confirmation prompt appeared. The row vanished from the Checking register; Checking 960.00 -> 1,000.00, Savings G2 40.00 -> 0.00 and the Savings G2 register no longer shows the other side (read after navigating there).

**After reload**

not reloaded in this step

**Notes**

Deleted from the Checking side; the paired row went with it.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations |

## Delete the Checking side of a loan payment

Fixture: [`delete/loan_payment2.json`](delete/loan_payment2.json) · operation `delete` · captured 2026-12-15

**Starting state**

Checking 960.00; AUD Car Loan -452.08 after a 50.00 payment

**UI steps**

1. select the payment row
2. More
3. Delete

**Observed result**

Row removed without a confirmation prompt. Checking 960.00 to 1,010.00 and AUD Car Loan -452.08 back to -500.00.

**After reload**

not checked yet

**Notes**

TX-PAY-01 style delete; the loan side followed. Loan balance returned exactly to -500.00.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations |

## Delete the Checking side of a card payment

Fixture: [`delete/payment_one_side.json`](delete/payment_one_side.json) · operation `delete` · captured 2026-12-15

**Starting state**

Checking working 975.00; AUD Visa 35.00

**UI steps**

1. payment row selected
2. More
3. Delete

**Observed result**

Row removed without a confirmation prompt. Checking 975.00 to 1,010.00 and AUD Visa 35.00 to 0.00 (sidebar), so the counterpart on the Visa side was deleted too.

**After reload**

not checked yet

**Notes**

TX-PAY-01 delete one side removes both.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations |

## Edit amount of a transfer between on-budget accounts

Fixture: [`edit/budget_transfer_amount.json`](edit/budget_transfer_amount.json) · operation `edit` · captured 2026-12-15

**Starting state**

Checking 975.00, Savings G2 25.00, transfer 25.00

**UI steps**

1. Open the transfer row in AUD Checking (select, Enter)
2. outflow 25.00 -> 40.00
3. Save

**Observed result**

Both sides changed to 40.00: Checking 975.00 -> 960.00, Savings G2 25.00 -> 40.00 (Savings G2 row inflow 40.00).

**After reload**

not reloaded in this step

**Notes**

Edited from the Checking side.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_payees, be_transactions |

## Edit the amount of the Checking side of a card payment

Fixture: [`edit/payment_amount.json`](edit/payment_amount.json) · operation `edit` · captured 2026-12-15

**Starting state**

Checking working 970.00; AUD Visa 40.00 via payment 40.00

**UI steps**

1. select the payment row
2. Enter
3. outflow 40 to 35
4. Save

**Observed result**

Checking working 970.00 to 975.00; sidebar AUD Visa 40.00 to 35.00, so the counterpart on the Visa side followed the edit (counterpart row's own fields not read).

**After reload**

not checked yet

**Notes**

TX-PAY-01 edit amount propagates to the other side.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_payees, be_transactions |

## Not captured or blocked

- **delete / loan_payment** (uncaptured): No-op window: stale element indexes, nothing clicked.
