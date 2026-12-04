# #66 LOAN-08 [reference-inferred, captured 2026-12-02]: the loan payoff
# simulator banner's dismissal is remembered, and it behaves globally: loans
# created after the dismissal and a never-dismissed pre-existing loan show no
# banner. Unconfirmed whether the scope is per user or per plan (budget); the
# reference account has one plan, so per-budget is the narrower storage.
class AddSimulatorBannerDismissedAtToBudgets < ActiveRecord::Migration[8.1]
  def change
    add_column :budgets, :simulator_banner_dismissed_at, :datetime
  end
end
