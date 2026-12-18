# YNAB public v1 contract, offline review bundle

This directory is a versioned reference, not a Budgetify runtime or API upgrade. It uses only the public published specification, public Budgetify source, and a previously recorded unauthenticated response. It contains no signed-in account trace or private web-app fixture. No endpoint was exercised to generate this bundle. It adds no runtime dependencies, routes, application code, or CI changes.

| File | What it proves |
|---|---|
| `openapi.yaml` and `LICENSE.upstream.md` | Pinned upstream documentation and its accompanying license. Not a capture. |
| `types.d.ts` | Generated shared TypeScript types for all documented operations, including request types and response shapes. Not a runtime validation of Budgetify. |
| `coverage.json` | All 45 documented operations across 31 paths and 92 documented operation/status pairs. Every documented response has its public JSON schema and an explicit missing-live-evidence label. Includes a static Budgetify route/request-test index. |
| `fixtures/get-user/401-no-token.json` | Actual JSON body printed by the Dec 13 unauthenticated public capture of `GET /v1/user`, recovered from that recorded output, not recreated from memory. The prior capture reported HTTP 401. A newline terminates the fixture; no headers or account information are included. This status is outside that operation's explicit status list in the pinned spec. |

Sources: [YNAB OpenAPI 1.95.0, pinned upstream revision](https://github.com/ynab/ynab-sdk-js/blob/6434a0d1f2af124c1a0107c1862cdaffb8975f9f/open_api_spec.yaml). [Budgetify static source revision 83cbd76](https://github.com/patricklinpl/budgetify/tree/83cbd76d21a7757ae2b1f2b74d2bf795109b6530). The existing Rails contract tests stay pinned to `test/fixtures/files/ynab_open_api_spec_v1.88.0.yaml`. The 1.95.0 files in this directory are a separate reference and are not loaded by the app or the Rails test suite. Static test entries point to literal request calls in contract/integration files. They do not assert every response status is exercised, that tests ran for this review, or that matched routes behave like YNAB. Extra Budgetify `/v1` routes are listed separately, not treated as YNAB contracts.

## Findings for review

- **Route gap:** 44 of 45 documented operations map to a literal Budgetify route and at least one literal test request. `DELETE /v1/plans/{plan_id}/payees/{payee_id}` is missing. It was added after the spec version used by the old payee issue.
- **Deprecated import is a documented no-op, but the HTTP contracts differ.** YNAB documents HTTP 200, an empty `data.transaction_ids` list, and no import. Budgetify's `TransactionsController#import` currently renders HTTP 201 with `transaction_ids`, `duplicate_import_ids`, and `server_knowledge`; its prior contract test explicitly expects `:created`. Verify or reconcile status and envelope separately from import behavior. Do not implement bank sync under this endpoint.
- **Unauthenticated error differs by static inspection.** The captured YNAB 401 reports error name `unauthorized`; Budgetify's `BaseController` uses `not_authorized` and different detail text. A general schema check is not exact payload parity. No new live comparison was run.
- **Authenticated evidence remains missing.** Examples include populated debt and target fields, Age of Money, and schedule materialization at a real fixture boundary. Exact private web actions (Expected Income and Share Your Win) and actual month rollover are outside what this public contract or the recovered 401 establishes. The private audit corpus and its history are not included.

## Reproduction

From the bundle root, using Python with PyYAML 6 and the pinned Budgetify checkout as a read-only input:

```sh
python contracts/ynab/build_coverage.py /path/to/budgetify > /tmp/ynab-coverage.json
cmp /tmp/ynab-coverage.json contracts/ynab/coverage.json
npx --yes openapi-typescript@7.10.1 contracts/ynab/openapi.yaml --check -o contracts/ynab/types.d.ts
npx --yes --package typescript@5.9.3 tsc --noEmit --strict contracts/ynab/types.d.ts
```

These commands audit local sources only. The package runner may fetch the pinned build tools if not already installed. No token is needed.
