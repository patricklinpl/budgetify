# Share Your Win

Source: `ynab_web_undocumented`. Redacted observations of the YNAB web app made with ordinary UI actions on a synthetic test plan. They describe what was observed; they are not an API contract and are not for replaying private calls.

## Dismiss the celebration with Not Now

Fixture: [`dismiss/close_modal.json`](dismiss/close_modal.json) · operation `dismiss` · captured 2026-12-14

**Starting state**

Celebration modal open.

**UI steps**

1. Not Now
2. reload

**Observed result**

Modal closed and the banner with Let's Celebrate was gone. The 'You did it!' progress text remained.

**After reload**

Banner did not return after reload.

**Notes**

Deleting both payment transfers afterwards restored AUD Checking $1,000.00 and loan -$500.00 (Payoff Date Nov 2027, 11 months) with no banner. Whether a dismissal flag persists, and whether a second payoff would show the banner again, is unverified. Not Now sent no write request in the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 2 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 3 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 4 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transactions |
| 5 | `GET /api/v2/user` | 200 | - |

## Open the payoff celebration

Fixture: [`view/celebration.json`](view/celebration.json) · operation `view` · captured 2026-12-14

**Starting state**

Loan at $0.00 with banner.

**UI steps**

1. Let's Celebrate

**Observed result**

Confetti animation and a modal: close X, 'Paid off!' graphic, 'Celebrate your YNAB win!', 'You paid off $500. Make this moment a memory by sharing it.', primary button 'Share Your Win', link 'Not Now'.

**After reload**

See dismiss/close_modal.

**Notes**

Share Your Win was inspected but not clicked. A separate "Share Your Progress" control on the loan page was not touched. Clicking Let's Celebrate sent a sync changing two be_settings entries whose values reference an account id (names redacted by the sanitizer). This is possibly the banner-seen state (unverified) and may remain as plan residue.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: be_settings; response: none |

## Not captured or blocked

- **preview / share_button** (blocked): Not clicked: inspection showed a plain <button type=button> ('ynab-button primary is-large') with no href, target, form action, aria-haspopup or aria-controls, so an external share cannot be ruled out. Its behaviour is unverified.
