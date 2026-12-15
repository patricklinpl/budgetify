# Hide and unhide in the payees manager (#65 PAYEE-02). A hidden payee keeps its
# transactions and still matches by name; it is only left out of suggestions.
class AddHiddenToPayees < ActiveRecord::Migration[8.0]
  def change
    add_column :payees, :hidden, :boolean, default: false, null: false
  end
end
