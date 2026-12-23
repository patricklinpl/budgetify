# Reflect filter and date range dismissal

This guide records current desktop Budgetify behavior for the Reflect portion of [#71 DLG-07](https://github.com/patricklinpl/budgetify/issues/71), with [#64](https://github.com/patricklinpl/budgetify/issues/64) as the report context. The filters and Date Range use the same anchored panel, but closing the panel does not reset every kind of draft.

| Surface | Dismissal | What survives |
| --- | --- | --- |
| Spending Trends **Categories** and **Accounts** | Cancel or Escape closes the picker and returns focus to its button. Clicking outside closes it. Opening the other picker closes the first. | Closing clears the search and restores the checkboxes to their state when the picker opened. The report keeps its applied filters. **Done** submits the selections. |
| **Date Range** on Spending Trends, Income v Expense, and Net Worth | Escape closes the panel and returns focus to its button. Clicking outside closes it without applying a range. Choosing a preset or clicking **Apply** changes the report instead. | The report and range label stay on the applied dates on dismissal. In Spending Trends, a typed custom month survives closing and reopening on the same page. Reloading the applied report and reopening starts from the applied dates again. |

In the [filter picker](../../app/views/users/reflect/_filter_picker.html.erb), dismissal runs the [picker reset](../../app/javascript/controllers/filter_picker_controller.js). The [Date Range panel](../../app/views/users/reflect/_range_picker.html.erb) uses the same [popover controller](../../app/javascript/controllers/popover_controller.js) without that reset. Neither closing action submits a report filter or changes ledger data.

## Evidence

- [Filter picker checks](../../test/system/reflect_trends_picker_test.rb) cover Cancel, Escape, switching pickers, and applying a filter with Done.
- [Date Range checks](../../test/system/reflect_range_popover_test.rb) cover the three report pages, Escape and focus, outside click, and preserving the account filter while applying a date range.
- A separate desktop Chromium check on Budgetify `5b3ecb5` used synthetic data. It searched for one category, cleared selections, then clicked outside. On reopening, the search was empty and the original selections were checked. It also changed the start month from October to September, pressed Escape, and reopened the Date Range panel. The draft still said September while the label and URL stayed on the applied October–November range. After reloading the applied report, the input showed October again. The checking balance and plan sync cursor stayed unchanged.

This is a desktop dismissal guide. It does not establish YNAB parity, mobile or assistive technology behavior, or whether report settings persist across sessions.
