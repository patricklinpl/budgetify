# Budgetify

Budgetify is a budgeting app under development. Its versioned API follows YNAB's response conventions and uses bearer authentication.
See [AGENT.md](AGENT.md) for the architecture, routes, authentication flow, local setup, and current implementation status.


## Authentication

`POST /loginUser` accepts email/password. Successful login establishes an app session; the browser loads the catalog before opening the budget selector. Signup and Google/Apple authentication are not implemented.

The public root serves the marketing site. The `app` subdomain is protected and redirects signed-out visitors to `/users/sign_in`.

The login response includes the user profile fields, with unavailable subscription/service fields set to `null` or `false`. It omits `user_budget` and `budget_version`.

## API

### `POST /loginUser`

Send JSON with `email` and `password`. Invalid credentials return:

```json
{
  "error": {
    "id": "user_not_found",
    "message": "Unauthorized: unknown username and/or password"
  }
}
```

On success, the response contains `error: null`, `session_token`, and `user`. The user ID is a UUID.

### `GET /v1/user`

Requires `Authorization: Bearer <session_token>` and returns the YNAB user envelope containing `data.user.id`.

### `GET /api/v1/catalog`

Requires a bearer token and returns the signed-in user's real budget catalog as `data.budgets`. It returns an empty list when that account has no budgets.

### `GET /users/budgets`

Requires a browser session and lists only the signed-in user's budgets. Select a budget to open `/users/budgets/:public_id`.

`DELETE /v1/session` revokes a session token.

### Keeping display names current in v1 delta caches

Budgetify does not resend posted or scheduled transactions, or their split lines, for a rename alone. The changed name is in the account, payee, or category delta. A fresh transaction read uses current names, but a cached `account_name`, `payee_name`, or `category_name` may still be from the previous read. This is Budgetify's sync rule; rename-only behavior in YNAB's public API has not been verified.

- Fetch `GET /v1/plans/{plan_id}/accounts`, `/payees`, and `/categories` (all under the same plan path). Index `data.accounts`, `data.payees`, and the categories inside `data.category_groups` by their `id`. Apply reference deltas by ID, honoring deleted entries. A card rename can also update its transfer payee and payment category, so sync all three lists.
- Display names by resolving the row's `account_id`, `payee_id`, and `category_id` against those indexes. Use a split line's own payee and category IDs and its parent account where the line has no account ID. Keep the `Split` label on the parent. A missing ID is not a rename.
- Keep a cursor for each list and filter combination. Request its next delta with `last_knowledge_of_server` and save its returned `data.server_knowledge` after applying the response. Save it even if the list is empty. Do not use the cursor from a different feed or write response to skip changes in this list.

A rename alone needs no transaction-cache rebuild. Applying the reference deltas is enough; subsequent actual transaction edits still arrive in their usual deltas.

## Development

```sh
bundle install
bin/rails db:prepare
bin/rails server
```
The marketing page is available at `http://localhost:3000/`; the app host is `http://app.localhost:3000/`. In deployment, point both the root domain and `app.<root-domain>` at this Rails service.

In `bin/rails console`, create a local account and a budget to test selection:

```ruby
user = User.create!(email_address: "you@example.com", password: "your-private-password", password_confirmation: "your-private-password")
user.budgets.create!(name: "Household")
```

Visit `http://app.localhost:3000/` to sign in; the app syncs the catalog and opens `/users/budgets`. Run the test suite with `bin/rails test`.
