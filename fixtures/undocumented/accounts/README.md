# Accounts

Source: `ynab_web_undocumented`. Redacted observations of the YNAB web app made with ordinary UI actions on a synthetic test plan. They describe what was observed; they are not an API contract and are not for replaying private calls.

## Change a cash account balance

Fixture: [`change_balance/adjust_working_balance.json`](change_balance/adjust_working_balance.json) · operation `change_balance` · captured 2026-12-14

**Starting state**

AUD Savings Renamed $250.00, RTA $1,250.00.

**UI steps**

1. Sidebar account > pencil (Edit Account)
2. Working Balance := 200.00
3. Save
4. reload

**Observed result**

Register gained 'Manual Balance Adjustment' outflow $50.00, category Inflow: Ready to Assign; balance $200.00; RTA $1,200.00. Dialog helper text: 'An adjustment transaction will be created automatically if you change this amount.'

**After reload**

Yes.

**Notes**

TRACK-01 analogue for cash. Changing the Starting Balance row itself was not attempted (the driver cannot address register cells). After this the dialog offered Close Account instead of Delete Account.

**Public v1 API (#330, separate corpus)**

PATCH account balance is not in the public API; adjustment appears as a transaction

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Set line of credit balance to 0

Fixture: [`change_balance/line_of_credit_to_zero.json`](change_balance/line_of_credit_to_zero.json) · operation `change_balance` · captured 2026-12-14

**Starting state**

AUD LOC -$100.00.

**UI steps**

1. Sidebar account > pencil (Edit Account)
2. Working Balance := 0.00
3. Save
4. reload

**Observed result**

AUD LOC $0.00; CREDIT $0.00.

**After reload**

Yes.

**Notes**

Cleanup step that creates history so Close Account is offered. Resulting adjustment row not read back.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_subcategory_budget_calculations, be_transactions |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Aborted attempt (no change)

Fixture: [`change_balance/tracking_account.json`](change_balance/tracking_account.json) · operation `change_balance` · captured 2026-12-14

**Starting state**

AUD Brokerage $4,000.00.

**UI steps**

1. Edit Account
2. Save

**Observed result**

Nothing changed (field not found by the driver).

**After reload**

Unchanged.

**Notes**

Ignore; see tracking_todays_balance.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 6 | `GET /api/v2/user` | 200 | - |

## Change tracking account Today's Balance

Fixture: [`change_balance/tracking_todays_balance.json`](change_balance/tracking_todays_balance.json) · operation `change_balance` · captured 2026-12-14

**Starting state**

AUD Brokerage $4,000.00, RTA $1,000.00.

**UI steps**

1. Sidebar account > pencil (Edit Account)
2. Today's Balance := 3500.00
3. Save
4. reload

**Observed result**

Register gained 'Manual Balance Adjustment' outflow $500.00; TRACKING $3,500.00; RTA unchanged.

**After reload**

Yes.

**Notes**

TRACK-01. Field is labelled 'Today's Balance' for tracking accounts ('Working Balance' for cash/credit).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Close Account then Cancel

Fixture: [`close_account/cancel.json`](close_account/cancel.json) · operation `close_account` · captured 2026-12-14

**Starting state**

AUD Brokerage $3,500.00.

**UI steps**

1. Sidebar account > pencil (Edit Account)
2. Close Account
3. Cancel
4. reload

**Observed result**

Dialog: 'Before you can close this account, the balance will have to be zeroed out. An adjustment transaction will be created for -$3,500.00.' Cancel left the account open at $3,500.00.

**After reload**

Yes.

**Notes**

TRACK-02 cancel. No first-party request seen.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 6 | `GET /api/v2/user` | 200 | - |

## Close zero line of credit

Fixture: [`close_account/line_of_credit_zero.json`](close_account/line_of_credit_zero.json) · operation `close_account` · captured 2026-12-14

**Starting state**

AUD LOC $0.00.

**UI steps**

1. Sidebar account > pencil (Edit Account)
2. Close Account
3. reload

**Observed result**

Closed with no confirmation; CLOSED AUD LOC $0.00. The AUD LOC category still listed under Credit Card Payments ($0.00) after reload.

**After reload**

Yes.

**Notes**

ACCT-LOC-01 (close, not delete).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_accounts; response: none |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Close a cash account with $200.00

Fixture: [`close_account/nonzero_balance.json`](close_account/nonzero_balance.json) · operation `close_account` · captured 2026-12-14

**Starting state**

AUD Savings Renamed $200.00, RTA $1,200.00.

**UI steps**

1. Sidebar account > pencil (Edit Account)
2. Close Account
3. Adjust Balance & Close
4. reload

**Observed result**

Confirm dialog: 'Before you can close this account, the balance will have to be zeroed out. An adjustment transaction will be created for -$200.00.' plus 'The money in this account will be removed from your plan. If you would like to keep it in your plan, you can transfer it to another account before closing this one.' After: Manual Balance Adjustment outflow $200.00 memo 'Closed Account'; account under CLOSED $0.00; RTA $1,000.00. Closed account: Add Transaction disabled, Link Account gone.

**After reload**

Yes.

**Notes**

TRACK-02 (cash). Closed-account Edit dialog offers Re-open and a greyed-out Delete (no explanation text seen).

**Public v1 API (#330, separate corpus)**

PATCH/close not in public API; accounts.closed is readable

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_accounts, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_transactions |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Close tracking account with a balance

Fixture: [`close_account/tracking_nonzero.json`](close_account/tracking_nonzero.json) · operation `close_account` · captured 2026-12-14

**Starting state**

AUD Brokerage $3,500.00.

**UI steps**

1. Sidebar account > pencil (Edit Account)
2. Close Account
3. Adjust Balance & Close
4. reload

**Observed result**

TRACKING group disappeared; CLOSED AUD Brokerage $0.00; RTA unchanged.

**After reload**

Yes.

**Notes**

TRACK-02.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_accounts, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Close zero tracking account

Fixture: [`close_account/tracking_zero.json`](close_account/tracking_zero.json) · operation `close_account` · captured 2026-12-14

**Starting state**

AUD Brokerage $0.00.

**UI steps**

1. Sidebar account > pencil (Edit Account)
2. Close Account
3. reload

**Observed result**

Closed with no confirmation; CLOSED $0.00.

**After reload**

Yes.

**Notes**

TRACK-02.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_accounts; response: none |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Close a zero-balance account

Fixture: [`close_account/zero_balance.json`](close_account/zero_balance.json) · operation `close_account` · captured 2026-12-14

**Starting state**

AUD Savings Renamed $0.00 with history.

**UI steps**

1. Sidebar account > pencil (Edit Account)
2. Close Account

**Observed result**

Closed immediately with no confirmation dialog; CLOSED $0.00; RTA unchanged.

**After reload**

Yes.

**Notes**

TRACK-02: closing at zero adds no adjustment dialog.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_accounts; response: none |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Add unlinked Checking account with a starting balance

Fixture: [`create_account/cash_checking_with_balance.json`](create_account/cash_checking_with_balance.json) · operation `create_account` · captured 2026-12-14

**Starting state**

New plan, no accounts, Dec 2026, CAD, DD/MM/YYYY.

**UI steps**

1. Add Account
2. Close (cancel on the picker)
3. Add Account
4. Add an Unlinked Account
5. typed nickname AUD Checking, type Checking, balance 1000.00
6. Close (cancel on the filled form)
7. Add Account
8. Add an Unlinked Account
9. nickname AUD Checking
10. Select account type... > Checking
11. balance 1000.00
12. Next
13. Done

**Observed result**

Sidebar CASH shows AUD Checking $1,000.00; All Accounts shows a Starting Balance inflow of $1,000.00 to Ready to Assign dated 14/12/2026; Ready to Assign $1,000.00.

**After reload**

Account and balance present after reload.

**Notes**

Both cancels closed the dialog with no confirmation prompt and no account appeared. Standing baseline account for later batches (not residue). The capture window includes the cancelled attempts.

**Public v1 API (#330, separate corpus)**

POST /plans/{plan_id}/accounts

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/direct_import/budgets/{id}/accounts` | 201 | - |
| 2 | `GET /api/direct_import/authorizations` | 200 | - |
| 3 | `GET /api/direct_import/budgets/{id}/accounts` | 200 | - |
| 4 | `GET /api/direct_import/institutions` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_payees, be_transactions |
| 8 | `GET /api/direct_import/budgets/{id}/accounts` | 200 | - |

## Add unlinked credit card with zero balance

Fixture: [`create_account/credit_card_zero_balance.json`](create_account/credit_card_zero_balance.json) · operation `create_account` · captured 2026-12-14

**Starting state**

AUD Checking $1,000.00, AUD Car Loan -$500.00, RTA $1,000.00, no credit cards.

**UI steps**

1. Add Account
2. Add an Unlinked Account
3. nickname AUD Visa
4. Select account type... > Credit Card
5. balance 0.00
6. Next
7. Done

**Observed result**

Sidebar gained a CREDIT group with AUD Visa $0.00; the plan gained a Credit Card Payments group with an AUD Visa category ($0.00 assigned/activity/available). RTA unchanged.

**After reload**

Present after the later batch reload.

**Notes**

Standing baseline account after this batch (balance 0.00).

**Public v1 API (#330, separate corpus)**

POST /plans/{plan_id}/accounts

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/direct_import/budgets/{id}/accounts` | 201 | - |
| 2 | `GET /api/direct_import/authorizations` | 200 | - |
| 3 | `GET /api/direct_import/budgets/{id}/accounts` | 200 | - |
| 4 | `GET /api/direct_import/institutions` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_monthly_account_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_payees, be_subcategories, be_transactions |
| 8 | `GET /api/direct_import/budgets/{id}/accounts` | 200 | - |

## Add account validation: empty name, non-numeric balance

Fixture: [`create_account/empty_name_and_bad_balance.json`](create_account/empty_name_and_bad_balance.json) · operation `create_account` · captured 2026-12-14

**Starting state**

Main plan, Dec 2026; AUD Checking $1,000.00, AUD Car Loan -$500.00, two cards $0.00, RTA $1,000.00.

**UI steps**

1. Add Account
2. Add an Unlinked Account
3. Select account type... > Savings
4. balance 'abc' (Next stays disabled while nickname empty)
5. nickname AUD Savings
6. balance 'abc' again
7. Next
8. Done

**Observed result**

With empty nickname Next was disabled. With nickname and balance 'abc' Next was enabled and the account was created with $0.00 (Starting Balance inflow $0.00), no error shown. RTA unchanged $1,000.00.

**After reload**

AUD Savings $0.00 present after reload.

**Notes**

ACCT-VALID-01. The non-numeric balance was silently saved as 0.00. The window also covers the cancel-free creation POST.

**Public v1 API (#330, separate corpus)**

POST /plans/{plan_id}/accounts

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/direct_import/budgets/{id}/accounts` | 201 | - |
| 2 | `GET /api/direct_import/authorizations` | 200 | - |
| 3 | `GET /api/direct_import/budgets/{id}/accounts` | 200 | - |
| 4 | `GET /api/direct_import/institutions` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_monthly_account_calculations, be_payees, be_transactions |

## Create Line of Credit owing 100.00

Fixture: [`create_account/line_of_credit_owed.json`](create_account/line_of_credit_owed.json) · operation `create_account` · captured 2026-12-14

**Starting state**

Baseline.

**UI steps**

1. Add Account
2. Add an Unlinked Account
3. nickname AUD LOC
4. type Line of Credit
5. balance 100.00
6. Next
7. Done
8. reload

**Observed result**

CREDIT group -$100.00; 'Credit Card Payments' gained category AUD LOC $0.00; register shows Starting Balance outflow $100.00 (category not needed), Record Payment and a '$0.00 Payment' button; RTA unchanged $1,000.00, CASH unchanged.

**After reload**

Yes.

**Notes**

ACCT-LOC-01. No category-pairing step. Delete Account was not pressed (see delete_account).

**Public v1 API (#330, separate corpus)**

POST /plans/{plan_id}/accounts

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/direct_import/budgets/{id}/accounts` | 201 | - |
| 2 | `GET /api/direct_import/authorizations` | 200 | - |
| 3 | `GET /api/direct_import/budgets/{id}/accounts` | 200 | - |
| 4 | `GET /api/direct_import/institutions` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_monthly_account_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_payees, be_subcategories, be_transactions |
| 8 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 9 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 10 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 11 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 12 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 13 | `GET /api/v2/user` | 200 | - |

## Add unlinked Auto Loan account with balance owed, rate and payment

Fixture: [`create_account/loan_with_balance.json`](create_account/loan_with_balance.json) · operation `create_account` · captured 2026-12-14

**Starting state**

AUD Checking $1,000.00 only.

**UI steps**

1. Add Account
2. Add an Unlinked Account
3. nickname AUD Car Loan
4. Select account type... > Auto Loan
5. Current account balance 500.00
6. Interest rate 5
7. Monthly payment required by your lender 50.00
8. Next
9. Skip (Optional: Pair a Category)
10. Done

**Observed result**

Sidebar LOANS shows AUD Car Loan -$500.00. Dialog fields asked: nickname, account type, current balance, interest rate (%), monthly payment required by lender; then an optional category pairing step (existing or new category), skipped. All Accounts shows a Starting Balance outflow of $500.00, category not needed.

**After reload**

Account and balance present after reload.

**Notes**

Standing baseline account for later batches (not residue). Left unpaired with any category.

**Public v1 API (#330, separate corpus)**

POST /plans/{plan_id}/accounts

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/direct_import/validate_unlinked_account` | 200 | - |
| 2 | `GET /api/direct_import/authorizations` | 200 | - |
| 3 | `GET /api/direct_import/budgets/{id}/accounts` | 200 | - |
| 4 | `POST /api/v1/direct_import/categories_for_pairing` | 200 | - |
| 5 | `POST /api/direct_import/budgets/{id}/accounts` | 201 | - |
| 6 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 8 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_monthly_account_calculations, be_payees, be_transactions |
| 9 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 10 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 11 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 12 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 13 | `GET /api/v2/user` | 200 | - |

## Create an unlinked Auto Loan with a new paired category

Fixture: [`create_account/loan_with_paired_category.json`](create_account/loan_with_paired_category.json) · operation `create_account` · captured 2026-12-15

**Starting state**

Baseline: AUD Checking 1,000.00, AUD Car Loan -500.00, RTA 1,000.00, no AUD Loan G2

**UI steps**

1. Add Account
2. Add an Unlinked Account
3. nickname AUD Loan G2
4. Select account type... > Auto Loan
5. balance 1000.00, interest rate 6, monthly payment 100.00
6. Next
7. 'Optional: Pair a Category' step: 'Create a new category'
8. new category name AUD Loan G2 Pay, group select = Bills (read back)
9. Next
10. Done

**Observed result**

Sidebar LOANS shows AUD Loan G2 -1,000.00. The pairing step offered 'Select an existing category' or 'Create a new category' (with a name box and a group select: New Category Group, Bills, Needs, Wants) and Skip. Plan now has category 'AUD Loan G2 Pay' whose inspector says 'Paired with AUD Loan G2 Account', with 'Available for Payment', 'Record Payment' and 'Debt Payment Target' sections.

**After reload**

not reloaded in this step

**Notes**

LOAN-06 setup. Disposable; deleted at the end of the run (see report for residue).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/direct_import/validate_unlinked_account` | 200 | - |
| 2 | `POST /api/v1/direct_import/categories_for_pairing` | 200 | - |
| 3 | `POST /api/direct_import/budgets/{id}/accounts` | 201 | - |
| 4 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_monthly_account_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_payees, be_subcategories, be_transactions |

## Create an unlinked Mortgage with escrow

Fixture: [`create_account/mortgage_with_escrow.json`](create_account/mortgage_with_escrow.json) · operation `create_account` · captured 2026-12-15

**Starting state**

AUD Loan G2 and baseline accounts; RTA 1,000.00

**UI steps**

1. Add Account
2. Add an Unlinked Account
3. nickname AUD Mortgage G2
4. Select account type... > Mortgage
5. balance 1000.00, interest rate 5, monthly payment 100.00
6. Next
7. 'Are there escrow installments or other fees included in your mortgage payments?' > Yes
8. escrow field 20.00
9. Next
10. pair-category step: Skip
11. Done

**Observed result**

Sidebar LOANS shows AUD Mortgage G2 -1,000.00. Loan page shows 5% interest rate, 100.00 minimum payment, 20.00 escrow, payoff date Jan 2028.

**After reload**

not reloaded in this step

**Notes**

The escrow question appeared as its own step after the first Next (only for Mortgage); the escrow amount went in a single field. Pairing skipped, no category created. Disposable; deleted at the end of the run.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/direct_import/validate_unlinked_account` | 200 | - |
| 2 | `POST /api/v1/direct_import/categories_for_pairing` | 200 | - |
| 3 | `POST /api/direct_import/budgets/{id}/accounts` | 201 | - |
| 4 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_monthly_account_calculations, be_payees, be_transactions |

## Create unlinked Savings with 250.00

Fixture: [`create_account/savings_250.json`](create_account/savings_250.json) · operation `create_account` · captured 2026-12-14

**Starting state**

Same as baseline plus AUD Savings $0.00.

**UI steps**

1. Add Account
2. Add an Unlinked Account
3. nickname AUD Savings 2
4. type Savings
5. balance 250.00
6. Next
7. Done

**Observed result**

CASH group $1,250.00, AUD Savings 2 $250.00, Starting Balance inflow to Ready to Assign; RTA $1,000.00 -> $1,250.00. Request POST /api/direct_import/budgets/{id}/accounts 201 (the picker also GETs direct_import authorizations/accounts/institutions; no bank was linked).

**After reload**

Present after reload.

**Notes**

ACCT-04. Name has the suffix 2 because AUD Savings already existed from the validation case.

**Public v1 API (#330, separate corpus)**

POST /plans/{plan_id}/accounts

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/direct_import/budgets/{id}/accounts` | 201 | - |
| 2 | `GET /api/direct_import/authorizations` | 200 | - |
| 3 | `GET /api/direct_import/budgets/{id}/accounts` | 200 | - |
| 4 | `GET /api/direct_import/institutions` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_payees, be_transactions |
| 8 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 9 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 10 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 11 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 12 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 13 | `GET /api/v2/user` | 200 | - |

## Add a second unlinked credit card with zero balance

Fixture: [`create_account/second_credit_card.json`](create_account/second_credit_card.json) · operation `create_account` · captured 2026-12-14

**Starting state**

AUD Visa $0.00 already added.

**UI steps**

1. Add Account
2. Add an Unlinked Account
3. nickname AUD Mastercard
4. Select account type... > Credit Card
5. balance 0.00
6. Next
7. Done

**Observed result**

Sidebar CREDIT shows AUD Visa $0.00 and AUD Mastercard $0.00; an AUD Mastercard payment category appeared. RTA $1,000.00.

**After reload**

Present after the later batch reload.

**Notes**

A driver slip first typed "AUD Mastercard" into the register search box and "0.00" into the nickname field; corrected before Next. Standing baseline account (balance 0.00).

**Public v1 API (#330, separate corpus)**

POST /plans/{plan_id}/accounts

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/direct_import/budgets/{id}/accounts` | 201 | - |
| 2 | `GET /api/direct_import/authorizations` | 200 | - |
| 3 | `GET /api/direct_import/budgets/{id}/accounts` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_monthly_account_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_payees, be_subcategories, be_transactions |

## Create tracking asset 4,000.00

Fixture: [`create_account/tracking_asset.json`](create_account/tracking_asset.json) · operation `create_account` · captured 2026-12-14

**Starting state**

Baseline plus closed/zero test accounts.

**UI steps**

1. Add Account
2. Add an Unlinked Account
3. nickname AUD Brokerage
4. type Asset (e.g. Investment)
5. balance 4000.00
6. Next
7. Done
8. reload

**Observed result**

Sidebar gained a TRACKING group $4,000.00; RTA unchanged $1,000.00; register has no CATEGORY column, Starting Balance inflow $4,000.00.

**After reload**

Yes.

**Notes**

TRACK-01. Account type list offered: Checking, Savings, Cash, Credit Card, Line of Credit, Mortgage, Auto Loan, Student Loan, Personal Loan, Medical Debt, Other Debt, Asset, Liability (ACCT-05).

**Public v1 API (#330, separate corpus)**

POST /plans/{plan_id}/accounts

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/direct_import/budgets/{id}/accounts` | 201 | - |
| 2 | `GET /api/direct_import/authorizations` | 200 | - |
| 3 | `GET /api/direct_import/budgets/{id}/accounts` | 200 | - |
| 4 | `GET /api/direct_import/institutions` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_monthly_account_calculations, be_payees, be_transactions |
| 8 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 9 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 10 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 11 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 12 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 13 | `GET /api/v2/user` | 200 | - |

## delete_without_confirmation

Fixture: [`delete_account/delete_without_confirmation.json`](delete_account/delete_without_confirmation.json) · operation `delete_account` · captured 2026-12-14

**Starting state**

AUD Delete Me (Checking, 0.00)

**UI steps**

1. Edit Account dialog
2. Delete Account

**Observed result**

The dialog has no confirmation: Delete Account deleted the account at once and went to All Accounts.

**After reload**

n/a

**Notes**

Window 05:41:23-36 named 'cancel' contains the delete (one POST). See edit_dialog_cancel for the cancel case. One POST /api/v1/catalog (200) in the window. Originally marked as a cancel attempt; the click deleted the account at once, so this window shows the deletion. The real cancel is edit_dialog_cancel.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_accounts, be_payees, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations |

## Edit Account dialog Cancel

Fixture: [`delete_account/edit_dialog_cancel.json`](delete_account/edit_dialog_cancel.json) · operation `delete_account` · captured 2026-12-14

**Starting state**

AUD Delete Me 0.00

**UI steps**

1. open Edit Account
2. click Cancel

**Observed result**

Dialog closed, account kept.

**After reload**

n/a

**Notes**

Cancel case. No first-party request recorded in the window (observation only).

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Delete AUD Delete Me (no transactions)

Fixture: [`delete_account/no_transactions.json`](delete_account/no_transactions.json) · operation `delete_account` · captured 2026-12-14

**Starting state**

AUD Delete Me Checking 0.00; RTA 1,000.00

**UI steps**

1. open Edit Account
2. click Delete Account

**Observed result**

No confirmation dialog; account removed immediately, view went to All Accounts; sidebar and RTA unchanged (1,000.00).

**After reload**

Account gone after reload.

**Notes**

Only a 0.00 starting-balance transaction existed. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_accounts, be_payees, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations |

## Delete AUD Delete Me 2 (25.00 starting balance)

Fixture: [`delete_account/with_transactions.json`](delete_account/with_transactions.json) · operation `delete_account` · captured 2026-12-14

**Starting state**

AUD Delete Me 2 Checking 25.00; sidebar CASH 1,025.00

**UI steps**

1. open Edit Account
2. click Delete Account

**Observed result**

Deleted at once with no warning; CASH back to 1,000.00 and RTA 1,000.00 (RTA before not read; sidebar cash was 1,025.00 before).

**After reload**

After reload no account; All Accounts list has no trace of it in the sidebar.

**Notes**

Starting-balance inflow of 25 removed together with the account. RTA-before unverified. One POST /api/v1/catalog (200) in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_accounts, be_payees, be_transaction_groups; response: be_account_calculations, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations |

## Save account notes

Fixture: [`edit_notes/save.json`](edit_notes/save.json) · operation `edit_notes` · captured 2026-12-14

**Starting state**

AUD Savings 2, empty notes.

**UI steps**

1. Sidebar account > pencil (Edit Account)
2. Account Notes := AUD note
3. Save
4. reload
5. reopen Edit Account

**Observed result**

Reopened dialog showed 'AUD note'.

**After reload**

Yes.

**Notes**

ACCT-03.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_accounts; response: none |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Rename then Cancel

Fixture: [`rename_account/cancel.json`](rename_account/cancel.json) · operation `rename_account` · captured 2026-12-14

**Starting state**

AUD Savings 2 $250.00.

**UI steps**

1. Sidebar account > pencil (Edit Account)
2. nickname := AUD Savings Renamed
3. Cancel

**Observed result**

Name unchanged.

**After reload**

Not reloaded separately; old name showed afterwards.

**Notes**

ACCT-03 cancel. No first-party request seen.

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Rename to an existing account name

Fixture: [`rename_account/duplicate_name_save.json`](rename_account/duplicate_name_save.json) · operation `rename_account` · captured 2026-12-14

**Starting state**

AUD Savings 2; AUD Checking exists.

**UI steps**

1. Sidebar account > pencil (Edit Account)
2. nickname := AUD Checking
3. Save

**Observed result**

Dialog stayed open with 'This account name already exists.'; no rename.

**After reload**

Name unchanged.

**Notes**

ACCT-03 validation. An earlier mark window 'rename_account/duplicate_name' is empty (driver timing) and should be ignored.

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Save an empty nickname

Fixture: [`rename_account/empty_name.json`](rename_account/empty_name.json) · operation `rename_account` · captured 2026-12-14

**Starting state**

AUD Savings 2.

**UI steps**

1. Sidebar account > pencil (Edit Account)
2. clear nickname
3. Save

**Observed result**

Dialog stayed open with 'The account name is required.'; name unchanged.

**After reload**

Name unchanged.

**Notes**

ACCT-03 validation.

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Rename account

Fixture: [`rename_account/rename.json`](rename_account/rename.json) · operation `rename_account` · captured 2026-12-14

**Starting state**

AUD Savings 2 $250.00.

**UI steps**

1. Sidebar account > pencil (Edit Account)
2. nickname := AUD Savings Renamed
3. Save
4. reload

**Observed result**

Sidebar showed AUD Savings Renamed $250.00.

**After reload**

New name after reload.

**Notes**

ACCT-03. An earlier window with this slug had no effect (driver could not find the field); the last window is the real one.

**Public v1 API (#330, separate corpus)**

PATCH account is not in the public API

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_accounts, be_payees; response: none |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Re-open a closed account

Fixture: [`reopen_account/after_close.json`](reopen_account/after_close.json) · operation `reopen_account` · captured 2026-12-14

**Starting state**

AUD Savings Renamed closed, $0.00.

**UI steps**

1. open CLOSED
2. account > pencil
3. Re-open
4. reload

**Observed result**

Back under CASH at $0.00 (not $200.00); RTA $1,000.00; no new transaction observed in the totals.

**After reload**

Yes.

**Notes**

TRACK-02.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_accounts; response: none |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Re-open closed tracking account

Fixture: [`reopen_account/tracking_after_close.json`](reopen_account/tracking_after_close.json) · operation `reopen_account` · captured 2026-12-14

**Starting state**

AUD Brokerage closed.

**UI steps**

1. CLOSED > AUD Brokerage > pencil
2. Re-open
3. reload

**Observed result**

TRACKING AUD Brokerage $0.00 (not $3,500.00); RTA unchanged.

**After reload**

Yes.

**Notes**

TRACK-02. Delete was disabled in the closed dialog (TRACK-03: has additional history).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_accounts; response: none |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Remove the star from an account

Fixture: [`star_account/unstar.json`](star_account/unstar.json) · operation `star_account` · captured 2026-12-14

**Starting state**

AUD Savings Renamed appeared under a STARRED group (it was starred during the session, probably by a stray driver click).

**UI steps**

1. account page > Toggle Starred
2. reload

**Observed result**

STARRED group disappeared.

**After reload**

Gone after reload.

**Notes**

Incidental cleanup; POST /api/v1/catalog.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_accounts; response: none |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Not captured or blocked

- **change_balance / starting_balance_only_account** (uncaptured): observed during cleanup, not marked
- **change_balance / starting_balance_row** (uncaptured): Not captured in the Dec 14 session, because the driver could not click register cells then. Not attempted again.
- **delete_account / opening_balance_only** (uncaptured): Superseded: batch C was blocked by an over-broad driver rule; batch D captured account deletion as no_transactions, with_transactions and delete_without_confirmation.
