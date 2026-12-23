# Loan payoff celebration dismissal

This guide records Budgetify desktop behavior for [#71 DLG-07](https://github.com/patricklinpl/budgetify/issues/71) and the payoff celebration in [#66](https://github.com/patricklinpl/budgetify/issues/66). **Let's Celebrate** opens the modal from the paid-off loan's banner. The modal has no editable draft.

| Action | What stays or changes |
| --- | --- |
| Click the shaded backdrop | The modal stays open. No dismissal is saved. |
| Press **Escape** | Only the modal closes. Focus returns to **Let's Celebrate**. The banner stays available after reload and can open the modal again. No dismissal is saved. |
| Click the modal's **Close** (×) or **Not Now** | The modal closes and the banner disappears. Budgetify saves the banner dismissal on that loan, so the banner stays gone after reload. |
| Click **Dismiss** (×) on the banner itself | The banner is dismissed and the same marker is saved without opening the modal. |

None of these actions changes the paid-off date, loan balance, or any transaction. The three buttons that save the dismissal update the loan's `celebration_dismissed_at` marker and advance the plan's sync cursor; Escape and the backdrop click do neither.

The [browser regression](../../test/system/loan_payoff_celebration_system_test.rb) compares the saved loan and transactions, and checks the banner after reload. See the [modal and banner controls](../../app/views/users/transactions/_loan_celebration.html.erb) and the [dismissal endpoint](../../app/controllers/users/accounts_controller.rb). The earlier YNAB reference capture showed **Not Now** closing the modal and the banner no longer showing. It did not verify what YNAB does with the modal's Close button, Escape, or the backdrop. This guide does not establish parity for those paths, mobile behavior, or **Share Your Win**.
