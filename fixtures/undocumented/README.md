# YNAB web app: undocumented behaviour fixtures

Redacted observations of what the YNAB web app (app.ynab.com) does when ordinary UI actions are taken on a synthetic test plan. Captured passively from a local browser; raw traffic never left the capture machine. Every fixture was sanitized and privacy-linted locally.

- `source` is always `ynab_web_undocumented`. The documented public v1 API is a separate corpus (`test/fixtures/files/ynab_open_api_spec_v1.88.0.yaml`, issue #330); do not mix them.
- These are observations for specs and Budgetify parity tests. They are not authorization to replay private calls.
- IDs are consistent synthetic ids (`account_3`, `category_12`, ...) so relationships survive across fixtures. `<redacted-text len=N>` marks free text that was not a known synthetic value.
- `index.json` maps feature + method/path (+ operation) + status to fixture paths and lists uncaptured or blocked scenarios with reasons.

## Features

| Feature | Scenarios | Not captured / blocked |
|---|---|---|
| [accounts](accounts/README.md) | 30 | 3 |
| [assignments](assignments/README.md) | 38 | 0 |
| [categories](categories/README.md) | 27 | 2 |
| [expected_income](expected_income/README.md) | 9 | 1 |
| [loans](loans/README.md) | 5 | 2 |
| [month_rollover](month_rollover/README.md) | 11 | 8 |
| [payees](payees/README.md) | 5 | 3 |
| [plan_settings](plan_settings/README.md) | 20 | 0 |
| [reconciliation](reconciliation/README.md) | 8 | 1 |
| [reflect](reflect/README.md) | 1 | 0 |
| [register](register/README.md) | 13 | 6 |
| [scheduled](scheduled/README.md) | 14 | 8 |
| [share_your_win](share_your_win/README.md) | 2 | 1 |
| [targets](targets/README.md) | 24 | 3 |
| [transactions](transactions/README.md) | 21 | 3 |
| [transfers](transfers/README.md) | 7 | 2 |
| [views](views/README.md) | 28 | 7 |
