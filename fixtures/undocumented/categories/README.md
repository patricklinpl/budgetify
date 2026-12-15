# Categories

Source: `ynab_web_undocumented`. Redacted observations of the YNAB web app made with ordinary UI actions on a synthetic test plan. They describe what was observed; they are not an API contract and are not for replaying private calls.

## Add category then Cancel

Fixture: [`add_category/cancel.json`](add_category/cancel.json) · operation `add_category` · captured 2026-12-14

**Starting state**

AUD Group empty.

**UI steps**

1. group Add Category (+)
2. name AUD Cat A
3. Cancel

**Observed result**

No category created.

**After reload**

Not reloaded separately.

**Notes**

CAT-01 cancel.

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Add category AUD Cat A

Fixture: [`add_category/create_cat_a.json`](add_category/create_cat_a.json) · operation `add_category` · captured 2026-12-14

**Starting state**

AUD Group empty.

**UI steps**

1. Add Category
2. AUD Cat A
3. OK

**Observed result**

AUD Cat A $0.00 added to the group.

**After reload**

Checked by reload after the action.

**Notes**

CAT-01.

**Public v1 API (#330, separate corpus)**

POST /plans/{plan_id}/categories

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_monthly_subcategory_budgets, be_subcategories; response: be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_monthly_subcategory_budgets, be_subcategories; response: be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Add category AUD Cat B

Fixture: [`add_category/create_cat_b.json`](add_category/create_cat_b.json) · operation `add_category` · captured 2026-12-14

**Starting state**

AUD Group has AUD Cat A.

**UI steps**

1. Add Category
2. AUD Cat B
3. OK

**Observed result**

AUD Cat B added ABOVE AUD Cat A (new categories go to the top of the group).

**After reload**

Checked by reload after the action.

**Notes**

CAT-01.

**Public v1 API (#330, separate corpus)**

POST /plans/{plan_id}/categories

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_monthly_subcategory_budgets, be_subcategories; response: be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |

## Add duplicate category name in a group

Fixture: [`add_category/duplicate_name.json`](add_category/duplicate_name.json) · operation `add_category` · captured 2026-12-14

**Starting state**

AUD Cat A, AUD Cat B.

**UI steps**

1. Add Category
2. AUD Cat A
3. OK

**Observed result**

'A category with this name already exists in this group'; not created.

**After reload**

Reload showed only A and B.

**Notes**

CAT-01 validation. Same name in a different group was not tried.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 6 | `GET /api/v2/user` | 200 | - |

## Add category with empty name

Fixture: [`add_category/empty_name.json`](add_category/empty_name.json) · operation `add_category` · captured 2026-12-14

**Starting state**

AUD Group empty.

**UI steps**

1. Add Category
2. OK

**Observed result**

'The category name is required.'

**After reload**

Nothing created.

**Notes**

CAT-01 validation.

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Add group then Cancel

Fixture: [`add_group/cancel.json`](add_group/cancel.json) · operation `add_group` · captured 2026-12-14

**Starting state**

Main plan, Dec 2026, RTA $1,000.00, template groups; no AUD groups.

**UI steps**

1. Category Group
2. name AUD Group
3. Cancel

**Observed result**

No group created.

**After reload**

Not reloaded separately.

**Notes**

CAT-01 cancel. No first-party request seen.

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Add group AUD Group

Fixture: [`add_group/create.json`](add_group/create.json) · operation `add_group` · captured 2026-12-14

**Starting state**

Main plan, Dec 2026, RTA $1,000.00, template groups; no AUD groups.

**UI steps**

1. Category Group
2. name AUD Group
3. OK

**Observed result**

Empty group AUD Group $0.00 appeared at the top of the plan, above Credit Card Payments.

**After reload**

Checked by reload after the action.

**Notes**

CAT-01. POST /api/v1/catalog.

**Public v1 API (#330, separate corpus)**

category groups in GET /plans/{plan_id}/categories

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_master_categories; response: none |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Add group with existing name

Fixture: [`add_group/duplicate_name.json`](add_group/duplicate_name.json) · operation `add_group` · captured 2026-12-14

**Starting state**

AUD Group R exists.

**UI steps**

1. Category Group
2. name AUD Group R
3. OK

**Observed result**

'This group name already exists'; no second group.

**After reload**

Not reloaded separately.

**Notes**

CAT-01 validation.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 6 | `GET /api/v2/user` | 200 | - |

## Add group with empty name

Fixture: [`add_group/empty_name.json`](add_group/empty_name.json) · operation `add_group` · captured 2026-12-14

**Starting state**

Main plan, Dec 2026, RTA $1,000.00, template groups; no AUD groups.

**UI steps**

1. Category Group
2. OK

**Observed result**

Inline 'The group name is required.'; popup stayed open.

**After reload**

Nothing created.

**Notes**

CAT-01 validation.

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Delete a category with no history

Fixture: [`delete_category/no_history.json`](delete_category/no_history.json) · operation `delete_category` · captured 2026-12-14

**Starting state**

AUD Cat C just added, $0.00.

**UI steps**

1. click category name
2. Edit category (pencil)
3. Delete

**Observed result**

Removed immediately, no confirmation or reassignment dialog.

**After reload**

Checked by reload after the action.

**Notes**

CAT-03.

**Public v1 API (#330, separate corpus)**

no public category delete

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Delete category with history, reassign to AUD Cat B

Fixture: [`delete_category/with_history.json`](delete_category/with_history.json) · operation `delete_category` · captured 2026-12-14

**Starting state**

AUD Cat A2 assigned $10.00, activity -$5.00 (transaction AUD Grocer on AUD Checking), available $5.00; RTA $990.00.

**UI steps**

1. click category name
2. Edit category (pencil)
3. Delete
4. Select category > AUD Cat B
5. Delete

**Observed result**

AUD Cat A2 gone; AUD Cat B Dec $10.00 / -$5.00 / $5.00; Jan 2027 preview AUD Cat B $0.00 / $0.00 / $5.00; register transaction category now 'AUD Group R: AUD Cat B'; RTA $990.00.

**After reload**

Checked by reload after the action.

**Notes**

CAT-04. Cash transaction case only (issue vector uses two card transactions). January is a navigation preview, not a rollover.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_money_movements, be_monthly_subcategory_budgets, be_subcategories, be_transaction_groups; response: be_money_movements, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_payees |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Delete category with history then Cancel

Fixture: [`delete_category/with_history_cancel.json`](delete_category/with_history_cancel.json) · operation `delete_category` · captured 2026-12-14

**Starting state**

AUD Cat A2 assigned $10.00, activity -$5.00 (transaction AUD Grocer on AUD Checking), available $5.00; RTA $990.00.

**UI steps**

1. click category name
2. Edit category (pencil)
3. Delete
4. Cancel

**Observed result**

Dialog 'Delete Category': 'Before you can delete the category AUD Cat A2, you'll need to reassign your past activity to a new category.' Select category (empty; Delete disabled until chosen). 'Here's what will be reassigned to the new category: All transactions [1]; All assigned amounts; Any remaining available amount'. Cancel left AUD Cat A2 with $10.00/-$5.00/$5.00.

**After reload**

Checked by reload after the action.

**Notes**

CAT-04 cancel.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 6 | `GET /api/v2/user` | 200 | - |

## Delete group with assigned money and no transactions

Fixture: [`delete_group/assigned_only.json`](delete_group/assigned_only.json) · operation `delete_group` · captured 2026-12-14

**Starting state**

Group AUD Temp with AUD Cat D assigned $12.00; RTA $978.00.

**UI steps**

1. click group name AUD Temp
2. Delete
3. confirm Delete

**Observed result**

Dialog 'Delete Category Group': 'There is money currently assigned to AUD Temp. When you delete this category group, all assigned amounts will be moved to Ready to Assign.' After Delete: group and category gone, RTA $990.00.

**After reload**

Checked by reload after the action.

**Notes**

CAT-06 (first half).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_master_categories, be_money_movements, be_monthly_subcategory_budgets, be_subcategories; response: be_money_movements, be_monthly_budget_calculations, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Delete an empty group

Fixture: [`delete_group/empty.json`](delete_group/empty.json) · operation `delete_group` · captured 2026-12-14

**Starting state**

AUD Empty group with no categories.

**UI steps**

1. click group name
2. Delete

**Observed result**

Removed immediately, no confirmation.

**After reload**

Checked by reload after the action.

**Notes**

CAT-05.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_master_categories; response: none |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Delete group with history, reassign to Groceries

Fixture: [`delete_group/with_history.json`](delete_group/with_history.json) · operation `delete_group` · captured 2026-12-14

**Starting state**

AUD Group R with AUD Cat B $10.00/-$5.00/$5.00; RTA $990.00.

**UI steps**

1. click group name
2. Delete
3. Select category > Groceries
4. Delete

**Observed result**

Group and category gone; Groceries $10.00 / -$5.00 / $5.00 (Needs totals match); RTA $990.00.

**After reload**

Checked by reload after the action.

**Notes**

CAT-06. Only one category in the group here (issue vector has four). Cleanup afterwards: deleted the 5.00 transaction and reset Groceries assigned to 0; RTA back to $1,000.00.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_master_categories, be_money_movements, be_monthly_subcategory_budgets, be_subcategories, be_transaction_groups; response: be_money_movements, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Delete group with history then Cancel

Fixture: [`delete_group/with_history_cancel.json`](delete_group/with_history_cancel.json) · operation `delete_group` · captured 2026-12-14

**Starting state**

AUD Group R: AUD Cat B $10.00/-$5.00/$5.00.

**UI steps**

1. click group name
2. Delete
3. Cancel

**Observed result**

Dialog: 'All [1] categories in the group AUD Group R will be reassigned to the selected category.' Select category; 'All transactions [1], All assigned amounts, Any remaining available amount'. Cancel preserved the group.

**After reload**

Checked by reload after the action.

**Notes**

CAT-06 cancel.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 6 | `GET /api/v2/user` | 200 | - |

## Hide an empty category

Fixture: [`hide_category/hide.json`](hide_category/hide.json) · operation `hide_category` · captured 2026-12-14

**Starting state**

AUD Cat B $0.00.

**UI steps**

1. click category name
2. Edit category (pencil)
3. Hide

**Observed result**

Row removed from group; a 'Hidden Categories' section appeared at the bottom.

**After reload**

Checked by reload after the action.

**Notes**

CAT-02.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: none |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Hide a category with money and activity

Fixture: [`hide_category/hide_with_history.json`](hide_category/hide_with_history.json) · operation `hide_category` · captured 2026-12-14

**Starting state**

AUD Cat A2 assigned $10.00, activity -$5.00 (transaction AUD Grocer on AUD Checking), available $5.00; RTA $990.00.

**UI steps**

1. click category name
2. Edit category (pencil)
3. Hide

**Observed result**

Group totals dropped to $0.00; Hidden Categories showed $10.00 / -$5.00 / $5.00; RTA unchanged $990.00.

**After reload**

Checked by reload after the action.

**Notes**

CAT-02 (values unchanged).

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: none |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Hide a populated group

Fixture: [`hide_group/hide_populated.json`](hide_group/hide_populated.json) · operation `hide_group` · captured 2026-12-14

**Starting state**

AUD Cat A2 assigned $10.00, activity -$5.00 (transaction AUD Grocer on AUD Checking), available $5.00; RTA $990.00.

**UI steps**

1. click group name AUD Group R
2. Hide

**Observed result**

Group disappeared; Hidden Categories showed aggregate $10.00 / -$5.00 / $5.00; RTA unchanged. Popup lists 'AUD Group R:' with AUD Cat B and AUD Cat A2.

**After reload**

Checked by reload after the action.

**Notes**

CAT-05.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_master_categories, be_subcategories; response: none |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Rename category then Cancel

Fixture: [`rename_category/cancel.json`](rename_category/cancel.json) · operation `rename_category` · captured 2026-12-14

**Starting state**

AUD Cat A.

**UI steps**

1. click category name
2. Edit category (pencil)
3. name AUD Cat A2
4. Cancel

**Observed result**

Name unchanged.

**After reload**

Not reloaded separately.

**Notes**

CAT-02 cancel.

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Rename category to sibling name

Fixture: [`rename_category/duplicate_name.json`](rename_category/duplicate_name.json) · operation `rename_category` · captured 2026-12-14

**Starting state**

AUD Cat A, AUD Cat B.

**UI steps**

1. click category name
2. Edit category (pencil)
3. name AUD Cat B
4. OK

**Observed result**

'A category with this name already exists in this group'.

**After reload**

Name unchanged.

**Notes**

CAT-02 validation.

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Rename category to empty

Fixture: [`rename_category/empty_name.json`](rename_category/empty_name.json) · operation `rename_category` · captured 2026-12-14

**Starting state**

AUD Cat A.

**UI steps**

1. click category name
2. Edit category (pencil)
3. clear name
4. OK

**Observed result**

'The category name is required.'

**After reload**

Name unchanged.

**Notes**

CAT-02 validation.

**Requests:** no first-party request was observed during this scenario (an observation, not a claim that the feature is client-only).

## Rename category

Fixture: [`rename_category/rename.json`](rename_category/rename.json) · operation `rename_category` · captured 2026-12-14

**Starting state**

AUD Cat A.

**UI steps**

1. click category name
2. Edit category (pencil)
3. name AUD Cat A2
4. OK

**Observed result**

Row showed AUD Cat A2, same position.

**After reload**

Checked by reload after the action.

**Notes**

CAT-02.

**Public v1 API (#330, separate corpus)**

PATCH /plans/{plan_id}/categories/{category_id}

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: none |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Rename group

Fixture: [`rename_group/rename.json`](rename_group/rename.json) · operation `rename_group` · captured 2026-12-14

**Starting state**

AUD Group.

**UI steps**

1. click group name
2. name AUD Group R
3. OK

**Observed result**

Group showed AUD Group R.

**After reload**

Checked by reload after the action.

**Notes**

CAT-05. Edit popup offers name, Hide, Delete, Cancel, OK.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_master_categories; response: none |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Unhide a category

Fixture: [`unhide_category/unhide.json`](unhide_category/unhide.json) · operation `unhide_category` · captured 2026-12-14

**Starting state**

AUD Cat B hidden.

**UI steps**

1. Hidden Categories
2. popup 'Click to unhide a category' > AUD Cat B

**Observed result**

Back in AUD Group R in its previous position; Hidden Categories section gone.

**After reload**

Checked by reload after the action.

**Notes**

CAT-02.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: none |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Unhide a category with history

Fixture: [`unhide_category/unhide_with_history.json`](unhide_category/unhide_with_history.json) · operation `unhide_category` · captured 2026-12-14

**Starting state**

AUD Cat A2 hidden.

**UI steps**

1. Hidden Categories
2. AUD Cat A2

**Observed result**

Back with $10.00 / -$5.00 / $5.00; RTA $990.00.

**After reload**

Checked by reload after the action.

**Notes**

CAT-02.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_subcategories; response: none |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Unhide by group header

Fixture: [`unhide_group/unhide_by_group.json`](unhide_group/unhide_by_group.json) · operation `unhide_group` · captured 2026-12-14

**Starting state**

Group hidden.

**UI steps**

1. Hidden Categories
2. 'AUD Group R:'

**Observed result**

Group, both categories and amounts returned; RTA $990.00.

**After reload**

Checked by reload after the action.

**Notes**

CAT-05.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_master_categories, be_subcategories; response: none |
| 2 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 5 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 6 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 7 | `GET /api/v2/user` | 200 | - |

## Not captured or blocked

- **move / category_to_other_group** (uncaptured): No menu-based move offered anywhere observed; drag only.
- **reorder / category_reorder** (uncaptured): No menu-based move in the category or group edit popups or multi-select panel; drag only, which the driver cannot do.
