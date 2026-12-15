# Per-payee opt-out for the new manual transaction editor (#65 PAYEE-02).
class AddManualCategorySuggestionsToPayees < ActiveRecord::Migration[8.1]
  def change
    add_column :payees, :manual_category_suggestions, :boolean, default: true, null: false
  end
end
