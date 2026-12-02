# #66 LOAN-08 [reference, captured 2026-12-02]: the loan page's celebration
# and pairing banners have a dismiss control and the dismissal is remembered.
# [engineering] stored per account as timestamps; paid_off_at marks the first
# close, which is what makes the celebration show (also after a re-open).
class AddLoanBannerStateToAccounts < ActiveRecord::Migration[8.1]
  def change
    add_column :accounts, :paid_off_at, :datetime
    add_column :accounts, :celebration_dismissed_at, :datetime
    add_column :accounts, :pair_banner_dismissed_at, :datetime
    reversible do |dir|
      dir.up do
        execute <<~SQL.squish
          UPDATE accounts SET paid_off_at = updated_at
          WHERE closed = #{connection.quoted_true}
            AND type IN ('mortgage','autoLoan','studentLoan','personalLoan','medicalDebt','otherDebt')
        SQL
      end
    end
  end
end
