# Loan Update Balance dismissal

This guide records current Budgetify desktop behavior for [#71 DLG-07](https://github.com/patricklinpl/budgetify/issues/71) and the loan Update Balance flow in [#66](https://github.com/patricklinpl/budgetify/issues/66). Update Balance is a page with several steps, not a modal dialog.

| Where you are | What Cancel leaves in place |
| --- | --- |
| **Lender balance** or **Interest rate** after choosing No | Cancel returns to the same loan register. The draft is discarded; the saved balance, interest rate and last balance-check time are unchanged. |
| **Changes** review showing the proposed adjustment | Cancel still returns to the register without posting an adjustment or changing the rate or balance-check time. Even if the review describes a changed rate, the rate shown there is a proposal until you continue. |
| **A fresh visit to Update Balance** | The first question shows the saved balance. Choose No and the lender-balance field starts empty; the interest rate step uses the saved rate as its starting value. |

**Next** on the Changes review is the separate action that applies the update. **Yes** on the initial balance question records that you checked the balance without adding a transaction. **Done** returns to the register after a completed update; it does not cancel it.

The [browser test](../../test/system/loan_update_balance_wizard_system_test.rb) visits all three draft/review steps on a synthetic loan, cancels each, and compares the loan record, transactions and plan sync cursor before and after. The existing successful Yes and No cases exercise the separate committing paths. See the [wizard view](../../app/views/users/balance_updates/show.html.erb) and [step handling](../../app/controllers/users/balance_updates_controller.rb). This guide does not claim YNAB parity or cover browser Back, mobile or other loan flows.
