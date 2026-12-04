# #66 LOAN-08 (#298): the Update Balance wizard's Yes path writes no
# transaction but advances the account's "Updated" timestamp [reference,
# captured 2026-12-02]. [engineering] stored on the account.
class AddBalanceCheckedAtToAccounts < ActiveRecord::Migration[8.0]
  def change
    add_column :accounts, :balance_checked_at, :datetime
  end
end
