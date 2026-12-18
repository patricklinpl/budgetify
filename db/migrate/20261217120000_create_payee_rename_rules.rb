# Payee renaming rules (#417): imported payee text that matches a rule is
# renamed to the rule's payee. [engineering] our own table; the YNAB API has
# no rules.
class CreatePayeeRenameRules < ActiveRecord::Migration[8.1]
  def change
    create_table :payee_rename_rules do |t|
      t.references :payee, null: false, foreign_key: true
      t.string :operator, null: false
      t.string :text, null: false
      t.timestamps
    end
  end
end
