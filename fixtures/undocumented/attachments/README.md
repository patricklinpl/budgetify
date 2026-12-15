# Attachments

Source: `ynab_web_undocumented`. Redacted observations of the YNAB web app made with ordinary UI actions on a synthetic test plan. They describe what was observed; they are not an API contract and are not for replaying private calls.

## Add an image to a transaction

Fixture: [`image/add_image.json`](image/add_image.json) · operation `image` · captured 2026-12-15

**Starting state**

AUD Checking row dated 15/12/2026, payee AUD Store, Vacation, memo 'AUD image row', outflow 1.00 (created just before, outside the window), no image; reloaded first

**UI steps**

1. drive.py upload-image 'AUD image row' aud_receipt.png (row not open)
2. no Save asked
3. wait 4 s

**Observed result**

The row's 'Add Image' button became 'Transaction Photo'. Traffic seen by the recorder: POST /uploads (blob, 200) and POST /api/transactions/{id}/images/ (201, empty body), then a GET of the image through /api/transactions/{id}/images/{id} (image/png, 200) with image-size query params. Both requests went to app.ynab.com, so first-party.

**After reload**

After reload the row still shows 'Transaction Photo'.

**Notes**

IMAGE-01. Synthetic aud_receipt.png only; no URL recorded here. No email/identity verification prompt appeared.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `POST /uploads` | 200 | - |
| 2 | `POST /api/transactions/{id}/images/` | 201 | - |
| 3 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_transaction_images |
| 4 | `GET /api/transactions/{id}/images/{id}` | 200 | - |
| 5 | `POST /api/v1/catalog` `getInitialUserData` | 200 | - |
| 6 | `POST /api/v1/catalog` `syncCatalogData` | 200 | - |
| 7 | `POST /api/v1/catalog` `syncFamilyData` | 200 | - |
| 8 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_account_calculations, be_accounts, be_budget, be_expected_income, be_master_categories, be_monthly_account_calculations, be_monthly_budget_calculations, be_monthly_budgets, be_monthly_subcategory_budget_calculations, be_monthly_subcategory_budgets, be_onboarding_events, be_payees, be_settings, be_subcategories, be_transaction_images, be_transactions |
| 9 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_money_movements |
| 10 | `GET /api/v2/user` | 200 | - |

## Remove an attached image

Fixture: [`image/remove_image.json`](image/remove_image.json) · operation `image` · captured 2026-12-15

**Starting state**

AUD image row with an attached image, viewer open

**UI steps**

1. Open viewer (Transaction Photo)
2. Delete Image
3. confirm dialog 'Are you sure you want to delete this image?' > Delete

**Observed result**

Image removed: the row's button went back to 'Add Image'. Recorder saw DELETE /api/transactions/{id}/images/{id} -> 204.

**After reload**

not reloaded in this step (re-read after the final reload)

**Notes**

IMAGE-01 remove.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `DELETE /api/transactions/{id}/images/{id}` | 204 | - |
| 2 | `POST /api/v1/catalog` `syncBudgetData` | 200 | request: none; response: be_transaction_images |

## View an attached image

Fixture: [`image/view_image.json`](image/view_image.json) · operation `image` · captured 2026-12-15

**Starting state**

AUD image row with a 'Transaction Photo' button (image attached, reloaded)

**UI steps**

1. Clicked 'Transaction Photo' on the register row

**Observed result**

A viewer opened with 'Delete Image', 'Download Image' and 'Close' buttons. Recorder saw one GET /api/transactions/{id}/images/{id} (image/png, 200, query img_q) from app.ynab.com.

**After reload**

not applicable

**Notes**

IMAGE-01 view. A first open before the BEGIN mark was closed and redone inside the window.

| # | Request | Status | Changed entities |
|---|---|---|---|
| 1 (primary) | `GET /api/transactions/{id}/images/{id}` | 200 | - |
