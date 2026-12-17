# YNAB parity check

Compares Budgetify's plan arithmetic with a reference model of YNAB's, over every
history in a bounded set. Background and results: issue #418.

```
bin/rails db:test:prepare
ruby script/ynab_parity/replay.rb
```

It prints how many histories differ and the simplest examples, and exits 1 if any do.
The full run takes several minutes with four workers. Use `MAX_EVENTS=2` for a
quick check, `SAMPLE_EVERY=2` to compare every second history, and `WORKERS` and
`EXAMPLES` to change the defaults of 4 and 5. Every
history is rolled back, in a temporary copy of the test database.

| File | What it does |
|---|---|
| `model.rb` | The reference model, with no Rails or Budgetify code |
| `histories.rb` | Generates 2,982 histories of one to three events over two months |
| `replay.rb` | Loads each history into Budgetify and compares the results |
| `test/parity/ynab_parity_model_test.rb` | Checks the model against committed YNAB fixtures; runs in CI |

CI replays a fixed sample (`MAX_EVENTS=2 SAMPLE_EVERY=2`: 207 histories, about 11 seconds
on six cores) in the `test` job; the full run is too slow for CI. At `ee8f9cd`, 1,517 histories
differed; #395, #396 and #399 together bring that to 0.

## Limits

- It is exhaustive only inside these bounds: one cash account, two cards, one category,
  nine kinds of event, fixed amounts, November and December 2026.
- Histories where a card balance goes above zero are left out (#328 ROLL-04).
- No two events share a date. Budgetify funds same-date purchases in order of the
  transaction's public id, which is random here, and the model funds them in the order
  its rows are given (#404). The same-date split is checked against the fixtures in
  `test/integration/same_date_card_order_test.rb`.
- In the model, uncategorized card spending and a card inflow that takes the balance past
  zero are [inferred], because the recording has little or no evidence of them.
- In the model, a month whose uncategorized cash rows net to an inflow adds nothing to
  the next month's Ready to Assign [engineering, unverified].
- `Ready to Assign` is compared before money assigned in later months is subtracted. If
  #409 changes what `MonthSerializer` returns, change the comparison with it.
